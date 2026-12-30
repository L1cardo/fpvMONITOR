import { PORT_ADAPTER_IDS } from '../model/Adapters';
import { BusinessError, usbManager } from '@kit.BasicServicesKit';
import fpvmonitor from 'libfpvmonitor.so';
import { RadioStatus, Stopped } from '../model/RadioStatus';
import { Settings, UsbMode } from '../model/Settings';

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
const STALL_MS: number = 4000;
const HEALTHY_MS: number = 10000;
const WEDGE_WINDOW_MS: number = 120000;
const WEDGE_ADVICE_COUNT: number = 3;
const LOSS_REOPENS: number = 3;
const HOLD_PICTURE_MS: number = 6000;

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

  private settings: Settings;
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
  private runningSince: number = 0;
  private lastBanks: number = -1;
  private banksMovedAt: number = 0;
  private checkedAt: number = 0;
  private wedges: number[] = [];
  private losses: number[] = [];
  private holding: boolean = false;

  constructor(settings: Settings, events: LinkEvents) {
    this.settings = settings;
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
    this.runningSince = 0;
    this.lastBanks = -1;
    this.banksMovedAt = 0;
    this.checkedAt = 0;
    this.wedges = [];
    this.losses = [];
    this.holding = false;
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
    this.lastBanks = -1;
    this.banksMovedAt = Date.now();
    this.checkedAt = this.banksMovedAt;
    this.tick(true);
  }

  private setState(state: LinkState, message: ResourceStr = '', cause: string = ''): void {
    if (this.state === state && this.message === message && this.cause === cause) {
      return;
    }
    if (this.holding && state !== LinkState.REOPENING) {
      this.holding = false;
      if (state !== LinkState.RUNNING) fpvmonitor.holdPicture(0);
    }
    this.state = state;
    this.message = message;
    this.cause = cause;
    if (cause) fpvmonitor.log('USB: ' + cause);
    this.events.onLinkChanged();
  }

  private isOurs(device: Readonly<usbManager.USBDevice>): boolean {
    for (let i = 0; i < PORT_ADAPTER_IDS.length; i++) {
      if (PORT_ADAPTER_IDS[i].vendor === device.vendorId && PORT_ADAPTER_IDS[i].product === device.productId) {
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

  private failLater(message: ResourceStr, cause: string = ''): void {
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

  private asksForUsb3(): boolean {
    if (this.settings.usbMode === UsbMode.USB3) return true;
    if (this.settings.usbMode === UsbMode.USB2) return false;
    return this.settings.usb3Chances > 0;
  }

  private noteUnplugged(): void {
    if (this.usb2 && this.settings.usb3Chances < 1) {
      this.settings.usb3Chances = 1;
      this.settings.save();
    }
    this.switchRequests = 0;
    this.switchDeadline = 0;
  }

  private sayLost(): void {
    let message: ResourceStr = $r('app.string.usb_missing');
    if (!this.asksForUsb3()) {
      message = $r('app.string.link_gone_after_switch_usb2_next');
    } else if (this.settings.usbMode === UsbMode.USB3) {
      message = $r('app.string.link_gone_after_switch_usb3_set');
    }
    this.setState(LinkState.FAILED, message);
  }

  usbModeChanged(): void {
    if (this.state === LinkState.FAILED && this.findAdapter() === null) {
      this.sayLost();
    }
  }

  check(status: RadioStatus): void {
    if (this.state !== LinkState.RUNNING || this.busy) return;
    this.busy = true;
    this.checkRunning(status).catch((error: Error) => {
      fpvmonitor.log('link: status check failed: ' + String(error));
    }).finally(() => {
      this.busy = false;
    });
  }

  private async checkRunning(status: RadioStatus): Promise<void> {
    const now: number = Date.now();
    if (now - this.checkedAt > 1500) this.banksMovedAt = now;
    this.checkedAt = now;
    if (status.banks !== this.lastBanks) {
      this.lastBanks = status.banks;
      this.banksMovedAt = now;
    }
    if (status.stopped === Stopped.WEDGED) {
      await this.reopenAfterWedge(status);
      return;
    }
    if (status.stopped === Stopped.USB2_TOO_SLOW) {
      await this.failForGood(
        $r('app.string.fpv_link_usb2_too_slow', Math.round(status.usb2MBs)), status.fault);
      return;
    }
    if (status.stopped === Stopped.OTHER && status.rxState === 'lost' &&
      await this.reopenAfterLoss(status)) {
      return;
    }
    let message: ResourceStr = '';
    let cause: string = status.fault;
    if (status.rxState === 'lost') {
      message = $r('app.string.link_not_answering');
    } else if (status.stopped !== Stopped.NONE) {
      message = $r('app.string.link_radio_stopped');
    } else if (!status.open) {
      message = $r('app.string.link_radio_stopped');
      cause = 'closed under the app';
    } else if (now - this.banksMovedAt > STALL_MS) {
      message = $r('app.string.link_no_data');
      cause = 'no samples for 4 s';
    } else {
      if (now - this.runningSince > HEALTHY_MS) this.failures = 0;
      return;
    }
    await this.releaseAdapter();
    if (!this.started) return;
    this.failLater(message, cause);
  }

  private async reopenAfterWedge(status: RadioStatus): Promise<void> {
    const now: number = Date.now();
    this.wedges.push(now);
    while (this.wedges.length > 0 && now - this.wedges[0] > WEDGE_WINDOW_MS) {
      this.wedges.shift();
    }
    const count: number = this.wedges.length;
    const message: ResourceStr = count >= WEDGE_ADVICE_COUNT ?
      $r('app.string.link_froze_often', count, 2) : $r('app.string.link_froze');
    fpvmonitor.log('link: USB data path wedged (' + count + ' in 2 min), reopening; ' + status.rxError);
    await this.reopenAtOnce(message, status.rxError);
  }

  private async reopenAfterLoss(status: RadioStatus): Promise<boolean> {
    if (this.findAdapter() === null) return false;
    const now: number = Date.now();
    while (this.losses.length > 0 && now - this.losses[0] > WEDGE_WINDOW_MS) {
      this.losses.shift();
    }
    if (this.losses.length >= LOSS_REOPENS) {
      this.failures = Math.max(this.failures, PERSISTENT_FAILURES - 1);
      fpvmonitor.log('link: adapter stopped answering after repeated reopens; treating as failure');
      return false;
    }
    this.losses.push(now);
    fpvmonitor.log('link: adapter stopped answering while plugged in, reopening; ' + status.fault);
    await this.reopenAtOnce($r('app.string.link_not_answering'), status.fault);
    return true;
  }

  private async reopenAtOnce(message: ResourceStr, cause: string): Promise<void> {
    fpvmonitor.holdPicture(HOLD_PICTURE_MS);
    this.holding = true;
    await this.releaseAdapter();
    if (!this.started) return;
    const device: Readonly<usbManager.USBDevice> | null = this.findAdapter();
    if (device === null) {
      this.setState(LinkState.NO_ADAPTER);
      return;
    }
    await this.beginConnect(device, LinkState.REOPENING, message, cause);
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
          this.switchRequests = 0;
          this.settings.usb3Chances = Math.max(0, this.settings.usb3Chances - 1);
          this.settings.save();
          fpvmonitor.log('link: adapter did not return from USB 3 switch');
          this.sayLost();
        }
        return;
      }
      if (this.state === LinkState.RUNNING) {
        if (device === null || device.name !== this.deviceName) {
          fpvmonitor.log('usb: adapter detached');
          this.noteUnplugged();
          await this.releaseAdapter();
          this.failures = 0;
          this.failingForGood = false;
          this.losses = [];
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
        this.noteUnplugged();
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

  private async beginConnect(device: Readonly<usbManager.USBDevice>, bringUp: LinkState = LinkState.OPENING,
    bringUpMessage: ResourceStr = '', bringUpCause: string = ''): Promise<void> {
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
    this.setState(bringUp, bringUpMessage || $r('app.string.fpv_status_opening'), bringUpCause);

    let switchResult: string = 'skipped';
    if (this.asksForUsb3() && this.switchRequests < MAX_SWITCH_REQUESTS) {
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
      this.usb2 = false;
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
    if (!this.usb2 && this.settings.usb3Chances < 2) {
      this.settings.usb3Chances = 2;
      this.settings.save();
    }
    this.runningSince = Date.now();
    this.lastBanks = -1;
    this.banksMovedAt = this.runningSince;
    this.checkedAt = this.runningSince;
    this.setState(LinkState.RUNNING);
    this.events.onRadioUp();
  }
}
