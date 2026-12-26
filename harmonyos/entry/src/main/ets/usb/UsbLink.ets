import { ADAPTER_IDS } from '../generated/Upstream';
import { BusinessError, usbManager } from '@kit.BasicServicesKit';
import fpvmonitor from 'libfpvmonitor.so';

export enum LinkState {
  NO_ADAPTER,
  PERMISSION,
  DENIED,
  SWITCHING,
  OPENING,
  REOPENING,
  RUNNING,
  WAITING,
  FAILED
}

export interface LinkEvents {
  onLinkChanged: () => void;
  onRadioUp: () => void;
}

const SWITCH_WAIT_MS: number = 14000;
const FIRST_RETRY_MS: number = 2500;
const RETRY_MS: number = 5000;
const SLOW_RETRY_MS: number = 10000;
const PERSISTENT_FAILURES: number = 4;
const MAX_SWITCH_REQUESTS: number = 2;

function errorText(error: Object): string {
  const err: BusinessError = error as BusinessError;
  if (err.message !== undefined && err.message.length > 0) {
    return err.message;
  }
  return err.toString();
}

export class UsbLink {
  state: LinkState = LinkState.NO_ADAPTER;
  message: ResourceStr = '';
  cause: string = '';
  started: boolean = false;
  usb2: boolean = false;

  private events: LinkEvents;
  private opening: Promise<string> | null = null;
  private closing: Promise<void> = Promise.resolve();
  private timer: number = -1;
  private busy: boolean = false;
  private pipe: usbManager.USBDevicePipe | null = null;
  private deviceName: string = '';
  private generation: number = 0;
  private switchRequests: number = 0;
  private switchDeadline: number = 0;
  private failures: number = 0;
  private nextAttempt: number = 0;
  private enumerationErrorLogged: boolean = false;
  private failingForGood: boolean = false;

  constructor(events: LinkEvents) {
    this.events = events;
  }

  start(): void {
    if (this.started) {
      return;
    }
    this.started = true;
    this.tick(true);
    this.timer = setInterval(() => {
      this.tick(false);
    }, 1000);
  }

  stop(): void {
    if (!this.started) {
      return;
    }
    this.started = false;
    if (this.timer >= 0) {
      clearInterval(this.timer);
      this.timer = -1;
    }
    const pendingClose = this.closing;
    this.closing = Promise.all([pendingClose, this.releaseAdapter()]).then(() => {});
    this.switchDeadline = 0;
    this.switchRequests = 0;
    this.nextAttempt = 0;
    this.usb2 = false;
    this.failingForGood = false;
    this.setState(LinkState.NO_ADAPTER);
  }

  retryNow(): void {
    if (!this.started || this.busy) {
      return;
    }
    this.generation++;
    this.failingForGood = false;
    this.failures = 0;
    this.switchRequests = 0;
    this.switchDeadline = 0;
    this.nextAttempt = 0;
    this.tick(true);
  }

  private setState(state: LinkState, message: ResourceStr = '', cause: string = ''): void {
    if (this.state === state && this.message === message && this.cause === cause) {
      return;
    }
    this.state = state;
    this.message = message;
    this.cause = cause;
    if (cause) fpvmonitor.log('USB: ' + cause);
    this.events.onLinkChanged();
  }

  private isOurs(device: Readonly<usbManager.USBDevice>): boolean {
    for (let i = 0; i < ADAPTER_IDS.length; i++) {
      if (ADAPTER_IDS[i].vendor === device.vendorId && ADAPTER_IDS[i].product === device.productId) {
        return true;
      }
    }
    return false;
  }

  private findAdapter(): Readonly<usbManager.USBDevice> | null {
    let devices: Array<Readonly<usbManager.USBDevice>> | null | undefined = null;
    try {
      devices = usbManager.getDevices();
    } catch (error) {
      if (!this.enumerationErrorLogged) {
        this.enumerationErrorLogged = true;
        fpvmonitor.log('usb: cannot enumerate devices: ' + errorText(error as Object));
      }
      return null;
    }
    if (devices === null || devices === undefined) {
      if (!this.enumerationErrorLogged) {
        this.enumerationErrorLogged = true;
        fpvmonitor.log('usb: device enumeration is unavailable');
      }
      return null;
    }
    this.enumerationErrorLogged = false;
    for (let i = 0; i < devices.length; i++) {
      if (this.isOurs(devices[i])) {
        return devices[i];
      }
    }
    return null;
  }

  private closePipe(pipe: usbManager.USBDevicePipe | null): void {
    if (pipe === null) {
      return;
    }
    try {
      usbManager.closePipe(pipe);
    } catch (error) {
      fpvmonitor.log('usb: closePipe failed: ' + errorText(error as Object));
    }
  }

  private async releaseAdapter(): Promise<void> {
    this.generation++;
    this.usb2 = false;
    const oldPipe: usbManager.USBDevicePipe | null = this.pipe;
    this.pipe = null;
    const pending = this.opening;
    // Keep the USB pipe alive until native code is finished with its borrowed fd.
    if (pending) await pending.catch(() => '');
    try {
      await fpvmonitor.closeAsync();
    } catch (error) {
      fpvmonitor.log('usb: native close failed: ' + errorText(error as Object));
    }
    this.closePipe(oldPipe);
  }

  private failLater(message: Resource, cause: string = ''): void {
    this.failures++;
    const delay: number = this.failures <= 1 ? FIRST_RETRY_MS :
      this.failures >= PERSISTENT_FAILURES ? SLOW_RETRY_MS : RETRY_MS;
    this.nextAttempt = Date.now() + delay;
    this.setState(LinkState.WAITING, message, cause);
  }

  /** The adapter is left until it is plugged in again or the user taps Try again. */
  async failForGood(message: ResourceStr, cause: string): Promise<void> {
    if (!this.started || this.failingForGood) {
      return;
    }
    this.failingForGood = true;
    const generation: number = this.generation + 1;
    this.generation = generation;
    fpvmonitor.log('link: ' + cause + ' (not opened again)');
    const release = this.closing.then(() => this.releaseAdapter());
    this.closing = release.then(() => {});
    await release;
    if (!this.started || generation + 1 !== this.generation) {
      return;
    }
    this.setState(LinkState.FAILED, message, cause);
  }

  private async tick(force: boolean): Promise<void> {
    if (!this.started || this.busy) {
      return;
    }
    this.busy = true;
    try {
      await this.closing;
      if (!this.started) return;
      const device: Readonly<usbManager.USBDevice> | null = this.findAdapter();
      if (!force && (this.state === LinkState.DENIED || this.state === LinkState.FAILED) &&
        device?.name === this.deviceName) return;
      if (force && this.state === LinkState.RUNNING) {
        this.setState(LinkState.REOPENING);
        await this.releaseAdapter();
        if (!this.started) return;
        this.setState(LinkState.NO_ADAPTER);
      }
      if (this.state === LinkState.SWITCHING) {
        if (device !== null) {
          await this.beginConnect(device);
        } else if (Date.now() >= this.switchDeadline) {
          this.switchDeadline = 0;
          this.setState(LinkState.FAILED, $r('app.string.usb_missing'));
        }
        return;
      }
      if (this.state === LinkState.RUNNING) {
        if (device === null || device.name !== this.deviceName) {
          fpvmonitor.log('usb: adapter detached');
          await this.releaseAdapter();
          this.failures = 0;
          this.switchRequests = 0;
          this.failingForGood = false;
          this.setState(LinkState.NO_ADAPTER);
        }
        return;
      }
      if (this.state === LinkState.OPENING || this.state === LinkState.REOPENING ||
        this.state === LinkState.PERMISSION) {
        return;
      }
      if (!force && this.nextAttempt > 0 && Date.now() < this.nextAttempt) {
        return;
      }
      if (device === null) {
        if (Date.now() < this.switchDeadline) {
          return;
        }
        this.switchDeadline = 0;
        this.switchRequests = 0;
        if (this.state !== LinkState.NO_ADAPTER) {
          this.setState(LinkState.NO_ADAPTER);
        }
        this.failingForGood = false;
        return;
      }
      await this.beginConnect(device);
    } finally {
      this.busy = false;
    }
  }

  private async beginConnect(device: Readonly<usbManager.USBDevice>): Promise<void> {
    const attempt = this.generation;
    this.deviceName = device.name;
    this.failingForGood = false;
    this.nextAttempt = 0;
    this.switchDeadline = 0;
    let granted: boolean = false;
    try {
      granted = usbManager.hasRight(device.name);
    } catch (error) {
      fpvmonitor.log('usb: hasRight failed: ' + errorText(error as Object));
    }
    if (!granted) {
      this.setState(LinkState.PERMISSION, $r('app.string.fpv_status_permission'));
      try {
        granted = await usbManager.requestRight(device.name);
        if (attempt !== this.generation) return;
      } catch (error) {
        if (attempt !== this.generation) return;
        this.setState(LinkState.DENIED, $r('app.string.fpv_status_denied'), errorText(error as Object));
        return;
      }
      if (!granted) {
        this.setState(LinkState.DENIED, $r('app.string.fpv_status_denied'));
        return;
      }
    }

    let pipe: Readonly<usbManager.USBDevicePipe>;
    let fd: number = -1;
    try {
      pipe = usbManager.connectDevice(device as usbManager.USBDevice);
      this.pipe = pipe;
      fd = usbManager.getFileDescriptor(pipe);
      if (fd < 0) throw new Error('USB file descriptor unavailable');
    } catch (error) {
      this.closePipe(this.pipe);
      this.pipe = null;
      this.failLater($r('app.string.usb_connect'), errorText(error as Object));
      return;
    }
    const generation: number = ++this.generation;
    fpvmonitor.log('usb: adapter ' + device.name + ' fd=' + fd + ' bus=' + pipe.busNum +
      ' address=' + pipe.devAddress);
    this.setState(LinkState.OPENING, $r('app.string.fpv_status_opening'));

    let switchResult: string = 'skipped';
    if (this.switchRequests < MAX_SWITCH_REQUESTS) {
      try {
        this.opening = fpvmonitor.usb3SwitchAsync(fd, pipe.busNum, pipe.devAddress);
        switchResult = await this.opening;
      } catch (error) {
        switchResult = 'failed: ' + errorText(error as Object);
      } finally {
        this.opening = null;
      }
    }
    if (generation !== this.generation) {
      return;
    }
    fpvmonitor.log('usb3 switch: ' + switchResult);

    if (switchResult.startsWith('requested')) {
      const oldPipe: usbManager.USBDevicePipe | null = this.pipe;
      this.pipe = null;
      this.closePipe(oldPipe);
      this.switchRequests++;
      this.switchDeadline = Date.now() + SWITCH_WAIT_MS;
      this.setState(LinkState.SWITCHING, $r('app.string.fpv_status_switching'));
      return;
    }
    let openError: string = '';
    try {
      this.opening = fpvmonitor.openAsync(fd, pipe.busNum, pipe.devAddress);
      openError = await this.opening;
    } catch (error) {
      openError = errorText(error as Object);
    } finally {
      this.opening = null;
    }
    if (generation !== this.generation) {
      return;
    }
    if (openError.length > 0) {
      await this.releaseAdapter();
      this.failLater($r('app.string.start_failed'), openError);
      return;
    }
    this.usb2 = !fpvmonitor.superspeed();
    this.failures = 0;
    this.setState(LinkState.RUNNING);
    this.events.onRadioUp();
  }
}
