import { deviceInfo, systemDateTime, usbManager } from '@kit.BasicServicesKit';
import { common } from '@kit.AbilityKit';
import fpvmonitor from 'libfpvmonitor.so';
import { PORT_ADAPTER_IDS } from './Adapters';
import { writeLogFile } from '../media/Capture';
import { LinkState, UsbLink } from '../usb/UsbLink';
import { RadioStatus, TestInfo } from './RadioStatus';
import { PhoneReading } from './WatchInfo';
import { Settings, UsbMode } from './Settings';

export enum UsbCheckKind {
  IDLE,
  MEASURING,
  WAITING,
  SAVING,
  SAVED,
  FAILED
}

export interface UsbCheckState {
  kind: UsbCheckKind;
  msps: number;
  doneS: number;
  words: string;
  name: string;
  why: string;
}

export interface UsbCheckHost {
  link: () => UsbLink | null;
  phone: () => PhoneReading | null;
  log: (message: string) => void;
  directory: () => string;
  logPath: () => string;
  onState: (state: UsbCheckState) => void;
  onFinished: () => void;
}

export function emptyUsbCheckState(): UsbCheckState {
  return { kind: UsbCheckKind.IDLE, msps: 0, doneS: 0, words: '', name: '', why: '' };
}

const RATE_SECONDS: number = 60;
const NO_DATA_MS: number = 30000;
const FIRST_BLOCK_MS: number = 5000;
const OPEN_MS: number = 15000;
const LATE_S: number = 5;
const GONE_MS: number = 10000;
const RATE_CHOICES: number[][] = [[1, 40], [2, 20]];

class UsbEvent {
  atMs: number;
  what: string;

  constructor(atMs: number, what: string) {
    this.atMs = atMs;
    this.what = what;
  }
}

class UsbTrouble {
  state: LinkState;
  text: string;

  constructor(state: LinkState, text: string) {
    this.state = state;
    this.text = text;
  }
}

class RatePart {
  at: number;
  said: TestInfo | null = null;
  noAnswer: boolean = false;

  constructor(at: number) {
    this.at = at;
  }
}

class RateRun {
  readonly sel: number;
  readonly msps: number;
  readonly begunAt: number;
  private parts: RatePart[] = [];
  private on: RatePart | null = null;
  private firstAt: number | null = null;
  private reopens: number = 0;
  private freezes: number = 0;
  private breaks: number = 0;

  constructor(sel: number, msps: number, begunAt: number) {
    this.sel = sel;
    this.msps = msps;
    this.begunAt = begunAt;
  }

  said(): boolean {
    for (const part of this.parts) {
      if (part.said !== null) return true;
    }
    return false;
  }

  private tests(): TestInfo[] {
    const out: TestInfo[] = [];
    for (const part of this.parts) {
      if (part.said !== null) out.push(part.said);
    }
    return out;
  }

  private elapsedS(t: number): number {
    return this.firstAt === null ? 0 : (t - this.firstAt) / 1000;
  }

  stream(t: number, again: boolean): boolean {
    if (again) this.reopens++;
    const left = RATE_SECONDS - this.elapsedS(t);
    if (left < 1) return false;
    this.on = new RatePart(t);
    this.parts.push(this.on);
    fpvmonitor.streamTest(this.sel, left);
    return true;
  }

  note(st: RadioStatus, t: number): void {
    if (this.on === null) return;
    this.on.noAnswer = st.rxState === 'lost';
    if (st.test === null) return;
    if (this.firstAt === null && st.test.banks > 0) {
      this.firstAt = t - Math.round(st.test.seconds * 1000);
    }
    this.on.said = st.test;
  }

  lost(unplugged: boolean): void {
    if (this.on === null) return;
    if (unplugged || this.on.noAnswer) this.breaks++;
    else this.freezes++;
    this.on = null;
  }

  over(t: number, opening: boolean): boolean {
    if (this.on !== null && this.on.said !== null && this.on.said.done) return true;
    if (this.firstAt !== null) {
      const tests = this.tests();
      let partsWithBanks = 0;
      for (const test of tests) {
        if (test.banks > 0) partsWithBanks++;
      }
      return this.elapsedS(t) >= RATE_SECONDS + (partsWithBanks === 1 ? LATE_S : 0);
    }
    const late = t - this.begunAt - NO_DATA_MS;
    const near = this.on !== null ? t - this.on.at < FIRST_BLOCK_MS : (opening && late < OPEN_MS);
    return late >= 0 && !near;
  }

  state(t: number): UsbCheckState {
    if (this.on === null) {
      return {
        kind: UsbCheckKind.WAITING, msps: this.msps, doneS: 0, words: '', name: '', why: ''
      };
    }
    return {
      kind: UsbCheckKind.MEASURING,
      msps: this.msps,
      doneS: Math.min(RATE_SECONDS, Math.floor(this.elapsedS(t))),
      words: '',
      name: '',
      why: ''
    };
  }

  result(t: number): RateCheck {
    const tests = this.tests();
    let withBanks = 0;
    for (const test of tests) {
      if (test.banks > 0) withBanks++;
    }
    const whole = withBanks === 1 && tests.length > 0 && tests[tests.length - 1].done;
    let seconds = 0;
    if (whole) {
      for (const test of tests) seconds += test.seconds;
    } else {
      seconds = Math.max(0, Math.min(RATE_SECONDS, this.elapsedS(t)));
    }
    return new RateCheck(this.msps, tests, seconds, this.reopens, this.freezes, this.breaks);
  }
}

class RateCheck {
  readonly msps: number;
  readonly parts: TestInfo[];
  readonly seconds: number;
  readonly reopens: number;
  readonly freezes: number;
  readonly breaks: number;
  readonly awayS: number;
  readonly expected: number;
  readonly lost: number;
  readonly saidSeconds: number;
  readonly badSeconds: number;
  readonly stale: number;
  readonly share: number;
  readonly late: boolean;
  readonly phoneSlow: boolean;
  readonly tried: boolean;
  readonly autoLeavesS: number;
  readonly fails: boolean;
  readonly carries: boolean;

  constructor(msps: number, parts: TestInfo[], seconds: number, reopens: number, freezes: number, breaks: number) {
    this.msps = msps;
    this.parts = parts;
    this.seconds = seconds;
    this.reopens = reopens;
    this.freezes = freezes;
    this.breaks = breaks;
    const aSecond = msps * 1000000 / 8192;
    let partSeconds = 0;
    let partLost = 0;
    let partBad = 0;
    let partStale = 0;
    let partExpected = 0;
    let partResetLost = 0;
    let partAppDropped = 0;
    let anyTuned = false;
    let autoLeaves = -1;
    for (const part of parts) {
      partSeconds += part.seconds;
      partLost += part.lost;
      partBad += part.badSeconds;
      partStale += part.stale;
      partExpected += part.expected;
      partResetLost += part.resetLost;
      partAppDropped += part.appDropped;
      if (part.tuned) anyTuned = true;
      if (autoLeaves < 0 && part.autoLeavesS >= 0) autoLeaves = part.autoLeavesS;
    }
    this.awayS = Math.max(0, seconds - partSeconds);
    this.expected = Math.floor(seconds * aSecond);
    this.lost = Math.min(this.expected, partLost + Math.floor(this.awayS * aSecond));
    this.saidSeconds = Math.round(seconds);
    this.badSeconds = Math.min(this.saidSeconds, partBad + Math.ceil(this.awayS));
    this.stale = partStale;
    this.share = (partLost - partResetLost) / Math.max(1, partExpected);
    this.late = partStale > partExpected * 0.05;
    this.phoneSlow = partAppDropped > partExpected * 0.005;
    this.tried = seconds > 0 || anyTuned;
    this.autoLeavesS = autoLeaves;
    this.fails = freezes > 0 || autoLeaves >= 0 || this.share > 0.005 || this.late ||
      (this.tried && seconds <= 0 && breaks === 0);
    this.carries = !this.fails && partSeconds >= 30;
  }
}

function nowMs(): number {
  try {
    return systemDateTime.getUptime(systemDateTime.TimeType.STARTUP);
  } catch (error) {
    return Date.now();
  }
}

function timestampName(date: Date): string {
  const two = (value: number): string => value.toString().padStart(2, '0');
  return date.getFullYear().toString().padStart(4, '0') + two(date.getMonth() + 1) +
    two(date.getDate()) + '-' + two(date.getHours()) + two(date.getMinutes()) + two(date.getSeconds());
}

function resourceText(context: common.Context, resource: Resource, ...args: Array<string | number>): string {
  try {
    return context.resourceManager.getStringSync(resource.id, ...args);
  } catch (error) {
    return '';
  }
}

function messageText(context: common.Context, message: ResourceStr): string {
  if (typeof message === 'string') return message;
  return resourceText(context, message as Resource);
}

function linkStateName(state: LinkState): string {
  switch (state) {
    case LinkState.NO_ADAPTER: return 'no adapter';
    case LinkState.PERMISSION: return 'permission';
    case LinkState.DENIED: return 'denied';
    case LinkState.SWITCHING: return 'switching';
    case LinkState.OPENING: return 'opening';
    case LinkState.REOPENING: return 'reopening';
    case LinkState.RUNNING: return 'running';
    case LinkState.WAITING: return 'waiting';
    case LinkState.FAILED: return 'failed';
    default: return 'unknown';
  }
}

function inList(states: LinkState[], state: LinkState): boolean {
  for (const item of states) {
    if (item === state) return true;
  }
  return false;
}

const GIVEN_UP: LinkState[] = [LinkState.NO_ADAPTER, LinkState.DENIED, LinkState.FAILED];
const TROUBLE: LinkState[] = [
  LinkState.NO_ADAPTER, LinkState.DENIED, LinkState.FAILED, LinkState.PERMISSION, LinkState.WAITING
];

export class UsbCheck {
  private context: common.Context;
  private settings: Settings;
  private host: UsbCheckHost;
  private active: boolean = false;
  private startedAt: number = 0;
  private events: UsbEvent[] = [];
  private rates: RateCheck[] = [];
  private rate: RateRun | null = null;
  private goneAt: number | null = null;
  private wasUp: boolean = false;
  private hot: boolean = false;
  private trouble: UsbTrouble | null = null;
  state: UsbCheckState = emptyUsbCheckState();

  constructor(context: common.Context, settings: Settings, host: UsbCheckHost) {
    this.context = context;
    this.settings = settings;
    this.host = host;
  }

  isRunning(): boolean {
    return this.active;
  }

  start(): boolean {
    if (this.active || this.state.kind === UsbCheckKind.SAVING) return false;
    this.host.log('usbtest: 40 and 20 MS/s, 60 s each');
    this.active = true;
    this.startedAt = nowMs();
    this.events = [];
    this.rates = [];
    this.rate = null;
    this.goneAt = null;
    this.wasUp = false;
    this.hot = false;
    this.trouble = null;
    const rate = this.beginRate();
    this.setState(rate.state(nowMs()));
    const link = this.host.link();
    if (link !== null && link.state === LinkState.RUNNING) {
      this.radioUp();
    } else {
      this.linkChanged();
      if (this.goneAt !== null) this.finish(nowMs());
    }
    return true;
  }

  stop(): void {
    if (!this.active) return;
    this.host.log('usbtest: stopped');
    this.active = false;
    this.rate = null;
    this.state = emptyUsbCheckState();
    this.host.onState(this.state);
    this.host.onFinished();
  }

  left(): void {
    if (!this.active) return;
    this.active = false;
    this.rate = null;
    this.state = {
      kind: UsbCheckKind.FAILED,
      msps: 0,
      doneS: 0,
      words: '',
      name: '',
      why: resourceText(this.context, $r('app.string.fpv_usb_check_left'))
    };
    this.host.onState(this.state);
    this.host.onFinished();
  }

  close(): void {
    this.active = false;
    this.rate = null;
  }

  radioUp(): void {
    if (!this.active || this.rate === null) return;
    const link = this.host.link();
    if (link === null) return;
    if (link.usb2) {
      this.say('the adapter: on USB 2');
      const resource = this.settings.usbMode === UsbMode.USB2 ?
        $r('app.string.usb_check_usb2_set') : $r('app.string.fpv_usb_check_usb2');
      this.trouble = new UsbTrouble(LinkState.RUNNING, resourceText(this.context, resource));
      this.finish(nowMs());
      return;
    }
    if (this.wasUp) this.say('the adapter is open again');
    this.goneAt = null;
    const more = this.rate.stream(nowMs(), this.wasUp);
    this.wasUp = true;
    if (!more) this.rateOver();
  }

  linkChanged(): void {
    if (!this.active || this.rate === null) return;
    const link = this.host.link();
    if (link === null) return;
    this.rate.lost(link.state === LinkState.NO_ADAPTER);
    const pieces: string[] = ['the adapter: ' + linkStateName(link.state)];
    const message = messageText(this.context, link.message);
    if (message.length > 0) pieces.push(message);
    if (link.cause.length > 0) pieces.push(link.cause);
    this.say(pieces.join('; '));
    if (inList(TROUBLE, link.state)) {
      let trouble = message;
      if (link.state === LinkState.DENIED) {
        trouble = resourceText(this.context, $r('app.string.fpv_status_denied')) + '. ' +
          resourceText(this.context, $r('app.string.fpv_status_denied_detail'));
      }
      this.trouble = new UsbTrouble(link.state, trouble);
    } else if (this.trouble !== null && this.trouble.state === LinkState.PERMISSION) {
      this.trouble = null;
    }
    this.goneAt = inList(GIVEN_UP, link.state) ? nowMs() : null;
  }

  note(st: RadioStatus): void {
    if (!this.active || this.rate === null) return;
    if (st.fallback && this.rates.length === 0 && !this.rate.said()) {
      this.say('(Auto had gone to 20 MS/s before this check)');
    }
    this.rate.note(st, nowMs());
  }

  poll(): void {
    if (!this.active || this.rate === null) return;
    const t = nowMs();
    const phone = this.host.phone();
    if (phone !== null && phone.thermal > 0 && t - this.startedAt > 2000) this.hot = true;
    const gone = this.goneAt;
    const link = this.host.link();
    const state = link === null ? LinkState.NO_ADAPTER : link.state;
    const opening = state === LinkState.OPENING || state === LinkState.REOPENING;
    if (gone !== null) {
      if (t - gone >= GONE_MS) this.finish(gone);
    } else if (this.rate.over(t, opening)) {
      if (this.wasUp) this.rateOver();
      else this.finish(t);
    }
    if (this.active && this.rate !== null) this.setState(this.rate.state(t));
  }

  private beginRate(): RateRun {
    const choice = RATE_CHOICES[this.rates.length];
    const rate = new RateRun(choice[0], choice[1], nowMs());
    this.rate = rate;
    this.say(choice[1] + ' MS/s');
    const phone = this.host.phone();
    if (phone !== null) {
      this.events.push(new UsbEvent(nowMs() - this.startedAt, 'phone: ' + this.phoneText(phone)));
    }
    return rate;
  }

  private rateOver(): void {
    if (this.rate === null) return;
    if (this.rates.length === RATE_CHOICES.length - 1) {
      this.finish(nowMs());
      return;
    }
    this.rates.push(this.rate.result(nowMs()));
    const rate = this.beginRate();
    const link = this.host.link();
    if (link !== null && link.state === LinkState.RUNNING) {
      rate.stream(nowMs(), false);
    }
  }

  private say(what: string): void {
    this.events.push(new UsbEvent(nowMs() - this.startedAt, what));
    this.host.log('usbtest: ' + what);
  }

  private finish(until: number): void {
    if (this.rate !== null) this.rates.push(this.rate.result(until));
    const measured = this.rates.slice();
    const wasUp = this.wasUp;
    this.active = false;
    this.rate = null;
    this.host.onFinished();
    if (wasUp) {
      this.save(this.verdict(measured), measured);
    } else {
      this.save(this.withoutRadio(), []);
    }
  }

  private setState(state: UsbCheckState): void {
    this.state = state;
    this.host.onState(state);
  }

  private phoneText(phone: PhoneReading): string {
    const parts: string[] = [];
    if (phone.batteryPct !== null) parts.push('battery ' + phone.batteryPct + '%');
    if (phone.batteryC !== null) parts.push('battery ' + phone.batteryC.toFixed(1) + ' C');
    parts.push('thermal level ' + phone.thermal);
    return parts.join(', ');
  }

  private linkNow(): string {
    const link = this.host.link();
    if (link !== null && link.state === LinkState.NO_ADAPTER) {
      return resourceText(this.context, $r('app.string.fpv_usb_check_gone'));
    }
    return this.trouble !== null ? this.trouble.text : '';
  }

  private withoutRadio(): string {
    const link = this.host.link();
    if (link !== null && link.state === LinkState.NO_ADAPTER) {
      const other = this.otherDevices()[0];
      if (other !== undefined) {
        return resourceText(this.context, $r('app.string.fpv_usb_check_unknown'), other);
      }
    }
    if (this.trouble !== null && this.trouble.text.length > 0) return this.trouble.text;
    return resourceText(this.context, $r('app.string.fpv_usb_check_no_start'), Math.round(NO_DATA_MS / 1000));
  }

  private verdict(rates: RateCheck[]): string {
    const pieces: string[] = [];
    let breaks = 0;
    for (const rate of rates) {
      pieces.push(this.rateText(rate));
      breaks += rate.breaks;
      for (const part of rate.parts) breaks += part.portResets;
    }
    if (breaks > 0) {
      const resource = breaks === 1 ? $r('app.string.usb_check_breaks_one') : $r('app.string.usb_check_breaks_other');
      pieces.push(resourceText(this.context, resource, breaks));
    }
    const rateAdvice = this.rateAdvice(rates);
    if (rateAdvice.length > 0) pieces.push(rateAdvice);
    const phoneAdvice = this.phoneAdvice(rates);
    if (phoneAdvice.length > 0) pieces.push(phoneAdvice);
    const link = this.linkNow();
    if (link.length > 0) pieces.push(link);
    let anyFails = false;
    for (const rate of rates) {
      if (rate.fails) anyFails = true;
    }
    if (this.hot && anyFails) pieces.push(resourceText(this.context, $r('app.string.fpv_usb_check_hot')));
    return pieces.join(' ');
  }

  private rateText(rate: RateCheck): string {
    if (rate.saidSeconds === 0) {
      return resourceText(this.context, rate.tried ? $r('app.string.fpv_usb_check_no_data') :
        $r('app.string.fpv_usb_check_not_tried'), rate.msps);
    }
    if (rate.badSeconds > 0) {
      return resourceText(this.context, $r('app.string.fpv_usb_check_drops'), rate.msps, rate.badSeconds,
        rate.saidSeconds);
    }
    if (rate.late) {
      const percent = rate.expected > 0 ? Math.round(100 * rate.stale / rate.expected) : 0;
      return resourceText(this.context, $r('app.string.fpv_usb_check_late'), rate.msps, percent);
    }
    return resourceText(this.context, $r('app.string.fpv_usb_check_no_drops'), rate.msps, rate.saidSeconds);
  }

  private less(a: RateCheck, b: RateCheck): boolean {
    return a.seconds > 0 && (b.seconds <= 0 || (b.badSeconds > 0 && a.badSeconds * 2 <= b.badSeconds));
  }

  private rateAdvice(rates: RateCheck[]): string {
    if (rates.length < RATE_CHOICES.length) return '';
    for (const rate of rates) {
      if (!rate.tried) return '';
    }
    const at40 = rates[0];
    const at20 = rates[1];
    let breaks = 0;
    for (const rate of rates) {
      breaks += rate.breaks;
      for (const part of rate.parts) breaks += part.portResets;
    }
    if (at40.carries) {
      return breaks === 0 ? resourceText(this.context, $r('app.string.fpv_usb_check_use_40')) : '';
    }
    if (!at40.fails) return '';
    if (at20.carries && at40.autoLeavesS >= 0 && at40.share < at20.share && this.less(at40, at20)) {
      return resourceText(this.context, $r('app.string.fpv_usb_check_better_at_40'));
    }
    if (at20.carries) return resourceText(this.context, $r('app.string.fpv_usb_check_use_20'));
    if (!at20.fails) return '';
    if (this.less(at20, at40)) {
      return resourceText(this.context, $r('app.string.fpv_usb_check_less'), at20.msps);
    }
    if (this.less(at40, at20)) {
      return resourceText(this.context, $r('app.string.fpv_usb_check_less'), at40.msps);
    }
    return resourceText(this.context, $r('app.string.fpv_usb_check_neither'));
  }

  private phoneAdvice(rates: RateCheck[]): string {
    let slow: RateCheck | null = null;
    for (const rate of rates) {
      if (rate.phoneSlow) slow = rate;
    }
    if (slow === null) return '';
    let slower = false;
    for (const choice of RATE_CHOICES) {
      if (choice[1] < slow.msps) slower = true;
    }
    let words = resourceText(this.context, $r('app.string.fpv_usb_check_phone_slow'), slow.msps);
    if (slower) {
      if (!slow.fails) words += ' ' + resourceText(this.context, $r('app.string.fpv_usb_check_phone_slow_rate'));
    } else if (this.settings.diversityMode === 1) {
      words += ' ' + resourceText(this.context, $r('app.string.fpv_usb_check_phone_slow_best'));
    }
    return words;
  }

  private otherDevices(): string[] {
    const out: string[] = [];
    try {
      const devices = usbManager.getDevices();
      for (const device of devices) {
        let known = false;
        for (const adapter of PORT_ADAPTER_IDS) {
          if (adapter.vendor === device.vendorId && adapter.product === device.productId) known = true;
        }
        if (!known) {
          const name = device.productName && device.productName.length > 0 ? ' ' + device.productName : '';
          out.push(device.vendorId.toString(16).padStart(4, '0') + ':' +
            device.productId.toString(16).padStart(4, '0') + name);
        }
      }
    } catch (error) {
      this.host.log('usbtest: cannot list USB devices');
    }
    return out;
  }

  private usbDevices(): string[] {
    const out: string[] = [];
    try {
      const devices = usbManager.getDevices();
      for (const device of devices) {
        let known = false;
        for (const adapter of PORT_ADAPTER_IDS) {
          if (adapter.vendor === device.vendorId && adapter.product === device.productId) known = true;
        }
        const name = device.productName && device.productName.length > 0 ? ' ' + device.productName : '';
        out.push(device.vendorId.toString(16).padStart(4, '0') + ':' +
          device.productId.toString(16).padStart(4, '0') + name +
          (known ? '' : ' (not an adapter fpvMONITOR knows)'));
      }
    } catch (error) {
      this.host.log('usbtest: cannot list USB devices');
    }
    return out;
  }

  private table(rates: RateCheck[]): string[] {
    const lines: string[] = [];
    for (const rate of rates) {
      const received = rate.expected <= 0 ? 'none' :
        (rate.lost === 0 ? '100%' :
          (Math.floor(10000 * (rate.expected - rate.lost) / Math.max(1, rate.expected)) / 100).toFixed(2) + '%');
      let longest = 0;
      let portResets = 0;
      let unwedged = 0;
      let restarts = 0;
      let holed = 0;
      let appDropped = 0;
      let pictureSeconds = 0;
      for (const part of rate.parts) {
        longest = Math.max(longest, part.longestMs);
        portResets += part.portResets;
        unwedged += part.unwedged;
        restarts += part.restarts;
        holed += part.holed;
        appDropped += part.appDropped;
        pictureSeconds += part.pictureS;
      }
      const auto = rate.autoLeavesS >= 0 ? 'after ' + Math.round(rate.autoLeavesS) + ' s' :
        (rate.msps === 40 ? 'no' : '-');
      lines.push(rate.msps + ' MS/s: measured ' + rate.seconds.toFixed(1) + ' s; data received ' + received +
        '; seconds with drops ' + rate.badSeconds + '; seconds with a picture ' + pictureSeconds +
        '; blocks lost ' + rate.lost + ' of ' + rate.expected +
        '; auto would have gone to 20 MS/s ' + auto + '; longest wait ' + longest + ' ms; adapter gone ' +
        rate.breaks + '; port resets ' + portResets + '; freezes ' + rate.freezes + '; reopens ' + rate.reopens +
        '; time without adapter ' + rate.awayS.toFixed(1) + ' s; unwedged ' + unwedged + '; restarts ' + restarts +
        '; holed ' + holed + '; stale ' + rate.stale + '; app dropped ' + appDropped);
    }
    return lines;
  }

  private report(words: string, rates: RateCheck[]): string {
    const lines: string[] = [];
    lines.push('fpvMONITOR USB check, ' + new Date().toISOString());
    lines.push(words);
    lines.push('');
    lines.push('Device: ' + deviceInfo.manufacture + ' ' + deviceInfo.productModel + ', HarmonyOS ' +
      deviceInfo.osFullName + ' (API ' + deviceInfo.sdkApiVersion + ')');
    lines.push('Hardware: ' + deviceInfo.hardwareModel + ', software ' + deviceInfo.softwareModel +
      ', ABI ' + deviceInfo.abiList + ', build ' + deviceInfo.buildType);
    const phone = this.host.phone();
    if (phone !== null) lines.push('Phone: ' + this.phoneText(phone));
    const devices = this.usbDevices();
    if (devices.length === 0) lines.push('Plugged in: nothing');
    for (const device of devices) lines.push('Plugged in: ' + device);
    lines.push('(HarmonyOS does not list a hub.)');
    if (rates.length > 0) {
      lines.push('');
      let core = -1;
      for (const rate of rates) {
        for (const part of rate.parts) {
          if (part.usbCore >= 0) core = part.usbCore;
        }
      }
      lines.push('USB interrupts: ' + (core >= 0 ? 'on core ' + core : 'core not found'));
      for (const line of this.table(rates)) lines.push(line);
    }
    lines.push('Please say in your report which OTG adapter or cable it is, whether there is a hub or a charger in between, and whether the same adapter works on another device.');
    lines.push('');
    lines.push('What happened:');
    const sorted = this.events.slice().sort((a: UsbEvent, b: UsbEvent) => a.atMs - b.atMs);
    for (const event of sorted) {
      lines.push((event.atMs / 1000).toFixed(1) + ' s  ' + event.what);
    }
    if (rates.length > 0) {
      lines.push('');
      lines.push('As the radio counted it:');
      for (const rate of rates) {
        for (const part of rate.parts) lines.push(part.json);
      }
    }
    return lines.join('\n') + '\n';
  }

  private save(words: string, rates: RateCheck[]): void {
    this.setState({ kind: UsbCheckKind.SAVING, msps: 0, doneS: 0, words: '', name: '', why: '' });
    const name = 'fpvmonitor-usb-check-' + timestampName(new Date()) + '.txt';
    try {
      const path = this.host.directory() + '/' + name;
      writeLogFile(path, this.host.logPath(), this.report(words, rates));
      this.host.log('usbtest: saved as ' + name);
      this.setState({ kind: UsbCheckKind.SAVED, msps: 0, doneS: 0, words: words, name: name, why: '' });
    } catch (error) {
      const why = words + ' ' + resourceText(this.context, $r('app.string.fpv_dev_capture_not_saved'),
        String(error));
      this.host.log('usbtest: not saved (' + String(error) + ')');
      this.setState({ kind: UsbCheckKind.FAILED, msps: 0, doneS: 0, words: words, name: '', why: why });
    }
  }
}
