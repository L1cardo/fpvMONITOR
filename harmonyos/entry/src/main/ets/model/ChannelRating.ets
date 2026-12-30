import { Channel, hdzChannelAt } from './Channels';
import { HDZ_SNAP_MHZ } from '../generated/Upstream';
import { SpectrumData, SpectrumSignal } from './RadioStatus';

export enum Rating {
  BEST = 0,
  FAIR = 1,
  TAKEN = 2
}

export enum WayKind {
  ON_AIR = 0,
  CLOCK = 1,
  BLIND_SPOT = 2
}

export interface InTheWay {
  kind: WayKind;
  signal: SpectrumSignal | null;
  mhz: number;
}

const CLOCK_MHZ: number = 40;
const CLOCK_REACH_MHZ: number = 4;
const CLOCK_REACH_HDZERO_MHZ: number = 11;
const TUNING_STEP_MHZ: number = 5;
const BLIND_SPOT_CLEAR_MHZ: number = 2;
const ANALOG_HALF_MHZ: number = 9;
const HDZERO_HALF_MHZ: number = 13.5;
const SWEEP_KEEP_MS: number = 600000;

function nearest(mhz: number, step: number): number {
  return Math.round(mhz / step) * step;
}

function isHdzero(signal: SpectrumSignal): boolean {
  const kind: string = signal.kind.toLowerCase();
  return kind === 'hdzero' || kind === 'hdzero_narrow';
}

function hdzeroChannel(signal: SpectrumSignal): Channel | null {
  if (!isHdzero(signal)) return null;
  return hdzChannelAt((signal.loMhz + signal.hiMhz) / 2, HDZ_SNAP_MHZ);
}

export function inTheWay(mhz: number, hdzero: boolean, beside: boolean,
  heard: SpectrumSignal[]): InTheWay | null {
  const half: number = hdzero ? HDZERO_HALF_MHZ : ANALOG_HALF_MHZ;
  const there: SpectrumSignal[] = [];
  for (let i = 0; i < heard.length; i++) {
    const signal: SpectrumSignal = heard[i];
    if (!(signal.loMhz < mhz + half && signal.hiMhz > mhz - half)) continue;
    const onChannel = hdzero ? hdzeroChannel(signal) : null;
    if (hdzero && onChannel !== null && onChannel.mhz === mhz) continue;
    there.push(signal);
  }
  const offset: number = Math.abs(mhz - nearest(mhz, TUNING_STEP_MHZ));
  const blind: boolean = hdzero ? offset !== 0 : !beside && offset < BLIND_SPOT_CLEAR_MHZ;
  const clock: number = nearest(mhz, CLOCK_MHZ);
  const clocked: boolean = hdzero ? clock !== mhz && Math.abs(mhz - clock) <= CLOCK_REACH_HDZERO_MHZ :
    Math.abs(mhz - clock) <= CLOCK_REACH_MHZ;
  for (let i = 0; i < there.length; i++) {
    if (there[i].active) return { kind: WayKind.ON_AIR, signal: there[i], mhz: 0 };
  }
  if (blind) return { kind: WayKind.BLIND_SPOT, signal: null, mhz: 0 };
  if (clocked) return { kind: WayKind.CLOCK, signal: null, mhz: clock };
  if (there.length > 0) return { kind: WayKind.ON_AIR, signal: there[0], mhz: 0 };
  return null;
}

export function ratingOf(way: InTheWay | null): Rating {
  if (way === null) return Rating.BEST;
  if (way.kind === WayKind.ON_AIR && way.signal !== null && way.signal.active) return Rating.TAKEN;
  return Rating.FAIR;
}

export class LastSweep {
  private spectrum: SpectrumData | null = null;
  private at: number = 0;

  note(spectrum: SpectrumData, now: number): void {
    if (spectrum.sweeps <= 0) return;
    this.spectrum = spectrum;
    this.at = now;
  }

  clear(): void {
    this.spectrum = null;
    this.at = 0;
  }

  over(channels: Channel[], now: number): SpectrumSignal[] | null {
    const spectrum = this.spectrum;
    if (spectrum === null || now - this.at >= SWEEP_KEEP_MS) return null;
    const end: number = spectrum.firstMhz + spectrum.binMhz * spectrum.db.length;
    for (let i = 0; i < channels.length; i++) {
      if (!(channels[i].mhz > spectrum.firstMhz && channels[i].mhz < end)) return null;
    }
    return spectrum.signals;
  }
}
