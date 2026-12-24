import { RadioStatus } from './RadioStatus';

export interface PhoneReading {
  batteryPct: number | null;
  batteryC: number | null;
  thermal: number;
}

export interface Reception {
  corrupt: boolean;
  value: number;
}

export interface WatchInfo {
  channel: string | null;
  mhz: number;
  offsetMhz: number | null;
  usb2: boolean;
  format: string | null;
  snrA: number | null;
  snrB: number | null;
  using: number | null;
  reception: Reception | null;
  usb: number | null;
  rateMsps: number | null;
  fellBack: boolean;
  gainDb: number | null;
  load: number | null;
  phone: PhoneReading | null;
  hdzero: boolean;
}

export enum Level {
  OK = 0,
  LOW = 1,
  BAD = 2
}

export class Levels {
  static readonly LOCK_LOW: number = 90;
  static readonly LOCK_BAD: number = 50;
  static readonly CORRUPT_LOW: number = 0.01;
  static readonly CORRUPT_BAD: number = 0.10;
  static readonly USB_LOW: number = 99;
  static readonly USB_BAD: number = 95;
  static readonly LOAD_LOW: number = 85;
  static readonly LOAD_BAD: number = 95;
  static readonly OFFSET_LOW: number = 2.0;
  static readonly BATTERY_LOW: number = 20;
  static readonly BATTERY_BAD: number = 10;
  static readonly HEAT_LOW: number = 38.0;

  static under(percent: number, low: number, bad: number): Level {
    if (percent < bad) return Level.BAD;
    if (percent < low) return Level.LOW;
    return Level.OK;
  }

  static reception(r: Reception | null): Level {
    if (r === null) return Level.OK;
    if (r.corrupt) {
      if (r.value >= Levels.CORRUPT_BAD) return Level.BAD;
      if (r.value >= Levels.CORRUPT_LOW) return Level.LOW;
      return Level.OK;
    }
    return Levels.under(r.value, Levels.LOCK_LOW, Levels.LOCK_BAD);
  }

  static usb(percent: number): Level {
    return Levels.under(percent, Levels.USB_LOW, Levels.USB_BAD);
  }

  static load(percent: number): Level {
    if (percent >= Levels.LOAD_BAD) return Level.BAD;
    if (percent >= Levels.LOAD_LOW) return Level.LOW;
    return Level.OK;
  }

  static offset(mhz: number): Level {
    return Math.abs(mhz) >= Levels.OFFSET_LOW ? Level.LOW : Level.OK;
  }

  static battery(percent: number): Level {
    if (percent <= Levels.BATTERY_BAD) return Level.BAD;
    if (percent <= Levels.BATTERY_LOW) return Level.LOW;
    return Level.OK;
  }

  static heat(p: PhoneReading): Level {
    if (p.thermal >= 3) return Level.BAD;
    if (p.thermal >= 1 || (p.batteryC ?? 0) >= Levels.HEAT_LOW) return Level.LOW;
    return Level.OK;
  }
}

class Seen {
  at: number;
  first: number;
  second: number;

  constructor(at: number, first: number, second: number) {
    this.at = at;
    this.first = first;
    this.second = second;
  }
}

export class RecentShare {
  private windowMs: number;
  private seen: Seen[] = [];

  constructor(windowMs: number) {
    this.windowMs = windowMs;
  }

  clear(): void {
    this.seen = [];
  }

  update(first: number, second: number, now: number): number | null {
    if (this.seen.length > 0) {
      const last = this.seen[this.seen.length - 1];
      if (now - last.at > this.windowMs || first < last.first || second < last.second) {
        this.seen = [];
      }
    }
    this.seen.push(new Seen(now, first, second));
    while (this.seen.length > 2 && this.seen[1].at <= now - this.windowMs) {
      this.seen.shift();
    }
    if (this.seen.length < 2) {
      return null;
    }
    const a = first - this.seen[0].first;
    const b = second - this.seen[0].second;
    return a + b <= 0 ? null : a / (a + b);
  }
}

export class RecentMean {
  private windowMs: number;
  private at: number[] = [];
  private values: number[] = [];

  constructor(windowMs: number) {
    this.windowMs = windowMs;
  }

  clear(): void {
    this.at = [];
    this.values = [];
  }

  update(value: number | null, now: number): number | null {
    if (value !== null) {
      this.at.push(now);
      this.values.push(value);
    }
    while (this.at.length > 0 && this.at[0] <= now - this.windowMs) {
      this.at.shift();
      this.values.shift();
    }
    if (this.values.length === 0) {
      return null;
    }
    let sum = 0;
    for (let i = 0; i < this.values.length; i++) {
      sum += this.values[i];
    }
    return sum / this.values.length;
  }
}

export class WatchFigures {
  private usb: RecentShare = new RecentShare(2000);
  private corrupt: RecentShare = new RecentShare(2000);
  private lock: RecentMean = new RecentMean(2000);
  private offset: RecentMean = new RecentMean(2000);
  private watchedMhz: number = -1;
  private watchedHdz: boolean = false;
  private hasWatched: boolean = false;

  clear(): void {
    this.hasWatched = false;
    this.usb.clear();
    this.corrupt.clear();
    this.lock.clear();
    this.offset.clear();
  }

  update(st: RadioStatus, channel: string | null, mhz: number, phone: PhoneReading | null,
    now: number): WatchInfo {
    if (!this.hasWatched || this.watchedMhz !== mhz || this.watchedHdz !== st.hdzero) {
      this.clear();
      this.watchedMhz = mhz;
      this.watchedHdz = st.hdzero;
      this.hasWatched = true;
    }
    const video = st.video;
    const antennas = st.antennas;
    let reception: Reception | null = null;
    if (st.hdzero) {
      if (st.hdzBlocks !== null) {
        const share = this.corrupt.update(st.hdzBlocks.bad, st.hdzBlocks.all - st.hdzBlocks.bad, now);
        if (share !== null) {
          reception = { corrupt: true, value: share };
        }
      }
    } else if (video !== null) {
      const mean = this.lock.update(video.lock, now);
      if (mean !== null) {
        reception = {
          corrupt: false,
          value: Math.max(0, Math.min(100, Math.round(mean * 100)))
        };
      }
    }
    const streaming = st.watchMsps > 0;
    const usbShare = this.usb.update(st.banks, st.streamDropped, now);
    const offsetValue = this.offset.update(st.carrierMhz === null ? null : st.carrierMhz - mhz, now);
    let using: number | null = null;
    if (antennas !== null && antennas.diversity.toLowerCase() === 'best') {
      using = antennas.active;
    }
    return {
      channel: channel,
      mhz: mhz,
      offsetMhz: offsetValue,
      usb2: streaming && !st.usb3,
      format: video !== null && video.locked && video.std ? video.std : null,
      snrA: antennas !== null ? antennas.snrA : st.snrDb,
      snrB: antennas !== null ? antennas.snrB : null,
      using: using,
      reception: reception,
      usb: usbShare === null ? null : Math.round(usbShare * 100),
      rateMsps: streaming ? Math.round(st.watchMsps) : null,
      fellBack: st.fallback && streaming,
      gainDb: st.gainAuto && streaming ? Math.round(st.gainDb) : null,
      load: Math.max(0, Math.min(100, Math.round(st.load * 100))),
      phone: phone,
      hdzero: st.hdzero
    };
  }
}

export class KeepingUp {
  demodFilled: boolean = false;
  private queuedSeen: number = 0;
  private heldUntil: number = 0;
  private behind: boolean = false;

  radioUp(): void {
    this.queuedSeen = 0;
  }

  update(st: RadioStatus, watching: boolean, now: number): boolean {
    const queued: number = st.queueDropped + st.decodeDropped;
    const full: boolean = watching && (queued > this.queuedSeen || st.load > 0.95);
    if (full) this.heldUntil = now + 5000;
    if (full || !this.behind) this.demodFilled = st.demodBusiest;
    this.queuedSeen = queued;
    const behind: boolean = watching && (now < this.heldUntil || st.lateBusy >= 3);
    this.behind = behind;
    return behind;
  }
}

export function wholeNumber(value: number): string {
  return Number.isFinite(value) ? Math.round(value).toString() : '0';
}

export function sharePercent(share: number): string {
  const percent = share * 100;
  if (percent <= 0) return '0';
  if (percent < 0.5) return '<1';
  return Math.round(percent).toString();
}

export function signedMhz(mhz: number): string {
  const tenths = Math.round(mhz * 10);
  const digits = (Math.abs(tenths) / 10).toFixed(1);
  return (tenths > 0 ? '+' : tenths < 0 ? '\u2212' : '\u00B1') + digits;
}
