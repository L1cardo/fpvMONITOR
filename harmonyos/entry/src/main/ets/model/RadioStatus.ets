export interface VideoInfo {
  locked: boolean;
  lock: number;
  std: string;
  rate: number;
  fps: number;
  colour: boolean;
  wide: boolean | null;
}

export interface PilotInfo {
  mhz: number;
  hdz: boolean;
  name: string;
  std: string;
  snr: number;
  ageS: number;
}

export interface AntennasInfo {
  diversity: string;
  active: number;
  snrA: number;
  snrB: number;
  snrC: number;
}

export interface HdzBlocks {
  all: number;
  bad: number;
}

export interface TestInfo {
  rateMsps: number;
  seconds: number;
  banks: number;
  expected: number;
  tuned: boolean;
  lost: number;
  resetLost: number;
  autoLeavesS: number;
  seqGaps: number;
  restarts: number;
  badSeconds: number;
  pictureS: number;
  longestMs: number;
  stale: number;
  holed: number;
  unwedged: number;
  portResets: number;
  appDropped: number;
  usbCore: number;
  done: boolean;
  json: string;
}

export enum Stopped {
  NONE = 0,
  WEDGED = 1,
  USB2_TOO_SLOW = 2,
  OTHER = 3
}

export interface RadioStatus {
  open: boolean;
  usb3: boolean;
  chip: string;
  rxState: string;
  rxError: string;
  lastFault: string;
  mode: string;
  watchHz: number;
  watchMsps: number;
  fallback: boolean;
  tunesBeside: boolean;
  stopped: Stopped;
  usb2MBs: number;
  fault: string;
  banks: number;
  streamDropped: number;
  queueDropped: number;
  decodeDropped: number;
  lateBusy: number;
  restarts: number;
  load: number;
  demodBusiest: boolean;
  gainAuto: boolean;
  gainDb: number;
  snrDb: number | null;
  carrierMhz: number | null;
  hdzero: boolean;
  undecodedMode: string | null;
  hdzBlocks: HdzBlocks | null;
  scanStep: number;
  scanSteps: number;
  video: VideoInfo | null;
  antennas: AntennasInfo | null;
  pilots: PilotInfo[];
  test: TestInfo | null;
  testDone: boolean;
}

interface RawVideo {
  locked?: boolean;
  lock?: number;
  std?: string;
  rate?: number;
  fps?: number;
  colour?: boolean;
  aspect?: string;
}

interface RawHdz {
  blocks?: number;
  bad_blocks?: number;
  decoded?: boolean;
  mode?: string;
}

interface RawAntennas {
  diversity?: string;
  active?: number;
  snr_a?: number;
  snr_b?: number;
  snr_c?: number;
}

interface RawPilot {
  mhz?: number;
  kind?: string;
  name?: string;
  std?: string;
  snr?: number;
  age_s?: number;
}

interface RawTest {
  rate_msps?: number;
  seconds?: number;
  banks?: number;
  expected?: number;
  tuned?: boolean;
  lost?: number;
  reset_lost?: number;
  auto_leaves_s?: number;
  seq_gaps?: number;
  restarts?: number;
  bad_seconds?: number;
  picture_s?: number;
  longest_ms?: number;
  stale?: number;
  holed?: number;
  unwedged?: number;
  port_resets?: number;
  queue_dropped?: number;
  decode_dropped?: number;
  usb_core?: number;
  done?: boolean;
}

interface RawStatus {
  open?: boolean;
  usb3?: boolean;
  chip?: string;
  rx_state?: string;
  rx_error?: string;
  last_fault?: string;
  mode?: string;
  watch_hz?: number;
  watch_msps?: number;
  fallback?: boolean;
  tunes_beside?: boolean;
  stopped?: string;
  usb2_mb_s?: number;
  banks?: number;
  stream_dropped?: number;
  dropped?: number;
  decode_dropped?: number;
  late_busy?: number;
  restarts?: number;
  dsp_load?: number;
  decode_load?: number;
  demod_load?: number;
  gain_auto?: boolean;
  gain_db?: number;
  snr_db?: number;
  carrier_mhz?: number;
  hdz?: RawHdz | null;
  kind?: string;
  scan_step?: number;
  scan_steps?: number;
  video?: RawVideo | null;
  antennas?: RawAntennas | null;
  pilots?: RawPilot[] | null;
  test?: RawTest | null;
}

function finite(value: number | undefined, fallback: number = 0): number {
  if (value === undefined || !Number.isFinite(value)) {
    return fallback;
  }
  return value;
}

export function emptyStatus(): RadioStatus {
  return {
    open: false,
    usb3: false,
    chip: '',
    rxState: '',
    rxError: '',
    lastFault: '',
    mode: '',
    watchHz: 0,
    watchMsps: 0,
    fallback: false,
    tunesBeside: false,
    stopped: Stopped.NONE,
    usb2MBs: 0,
    fault: '',
    banks: 0,
    streamDropped: 0,
    queueDropped: 0,
    decodeDropped: 0,
    lateBusy: 0,
    restarts: 0,
    load: 0,
    demodBusiest: false,
    gainAuto: true,
    gainDb: 0,
    snrDb: null,
    carrierMhz: null,
    hdzero: false,
    undecodedMode: null,
    hdzBlocks: null,
    scanStep: 0,
    scanSteps: 0,
    video: null,
    antennas: null,
    pilots: [],
    test: null,
    testDone: false
  };
}

export function parseStatus(text: string): RadioStatus {
  let raw: RawStatus | null = null;
  try {
    raw = JSON.parse(text) as RawStatus | null;
  } catch (error) {
    return emptyStatus();
  }
  if (raw === null) {
    return emptyStatus();
  }
  const out: RadioStatus = emptyStatus();
  out.open = raw.open === true;
  out.usb3 = raw.usb3 === true;
  out.chip = raw.chip ?? '';
  out.rxState = raw.rx_state ?? '';
  out.rxError = raw.rx_error ?? '';
  out.lastFault = raw.last_fault ?? '';
  out.mode = raw.mode ?? '';
  out.watchHz = finite(raw.watch_hz);
  out.watchMsps = finite(raw.watch_msps);
  out.fallback = raw.fallback === true;
  out.tunesBeside = raw.tunes_beside === true;
  const stopped: string = raw.stopped ?? '';
  out.stopped = stopped === 'wedged' ? Stopped.WEDGED :
    stopped === 'usb2_too_slow' ? Stopped.USB2_TOO_SLOW :
      stopped.length > 0 ? Stopped.OTHER : Stopped.NONE;
  out.usb2MBs = finite(raw.usb2_mb_s);
  out.fault = out.rxError.length > 0 ? out.rxError : out.lastFault;
  out.banks = finite(raw.banks);
  out.streamDropped = finite(raw.stream_dropped);
  out.queueDropped = finite(raw.dropped);
  out.decodeDropped = finite(raw.decode_dropped);
  out.lateBusy = finite(raw.late_busy);
  out.restarts = finite(raw.restarts);
  out.load = Math.max(finite(raw.dsp_load), finite(raw.decode_load));
  const demodLoad: number = finite(raw.demod_load);
  out.demodBusiest = demodLoad > 0 && demodLoad >= out.load;
  out.gainAuto = raw.gain_auto !== false;
  out.gainDb = finite(raw.gain_db);
  out.snrDb = raw.snr_db !== undefined && Number.isFinite(raw.snr_db) ? raw.snr_db : null;
  out.carrierMhz = raw.carrier_mhz !== undefined && Number.isFinite(raw.carrier_mhz) && raw.carrier_mhz > 0 ?
    raw.carrier_mhz : null;
  out.hdzero = raw.kind === 'hdzero';
  if (raw.hdz !== undefined && raw.hdz !== null && raw.hdz.decoded === false &&
    raw.hdz.mode !== undefined && raw.hdz.mode.length > 0) {
    out.undecodedMode = raw.hdz.mode;
  }
  if (raw.hdz !== undefined && raw.hdz !== null && raw.hdz.blocks !== undefined) {
    out.hdzBlocks = {
      all: finite(raw.hdz.blocks),
      bad: finite(raw.hdz.bad_blocks)
    };
  }
  out.scanStep = finite(raw.scan_step);
  out.scanSteps = finite(raw.scan_steps);
  if (raw.test !== undefined && raw.test !== null) {
    const test = raw.test;
    out.test = {
      rateMsps: finite(test.rate_msps),
      seconds: finite(test.seconds),
      banks: finite(test.banks),
      expected: finite(test.expected),
      tuned: test.tuned === true,
      lost: finite(test.lost),
      resetLost: finite(test.reset_lost),
      autoLeavesS: test.auto_leaves_s !== undefined ? finite(test.auto_leaves_s, -1) : -1,
      seqGaps: finite(test.seq_gaps),
      restarts: finite(test.restarts),
      badSeconds: finite(test.bad_seconds),
      pictureS: finite(test.picture_s),
      longestMs: finite(test.longest_ms),
      stale: finite(test.stale),
      holed: finite(test.holed),
      unwedged: finite(test.unwedged),
      portResets: finite(test.port_resets),
      appDropped: finite(test.queue_dropped) + finite(test.decode_dropped),
      usbCore: test.usb_core !== undefined ? finite(test.usb_core, -1) : -1,
      done: test.done === true,
      json: JSON.stringify(test)
    };
  }
  out.testDone = out.test !== null && out.test.done;
  if (raw.video !== undefined && raw.video !== null) {
    const aspect: string = raw.video.aspect ?? '';
    out.video = {
      locked: raw.video.locked === true,
      lock: finite(raw.video.lock),
      std: raw.video.std ?? '',
      rate: finite(raw.video.rate),
      fps: finite(raw.video.fps),
      colour: raw.video.colour === true,
      wide: aspect === '16:9' ? true : aspect === '4:3' ? false : null
    };
  }
  if (raw.antennas !== undefined && raw.antennas !== null) {
    out.antennas = {
      diversity: raw.antennas.diversity ?? 'off',
      active: finite(raw.antennas.active),
      snrA: finite(raw.antennas.snr_a),
      snrB: finite(raw.antennas.snr_b),
      snrC: finite(raw.antennas.snr_c)
    };
  }
  const pilots: RawPilot[] = raw.pilots ?? [];
  for (let i = 0; i < pilots.length; i++) {
    const p: RawPilot = pilots[i];
    out.pilots.push({
      mhz: finite(p.mhz),
      hdz: p.kind === 'hdzero',
      name: p.name ?? '',
      std: p.std ?? '',
      snr: finite(p.snr),
      ageS: finite(p.age_s)
    });
  }
  return out;
}

export interface SpectrumCarrier {
  mhz: number;
  width: number;
  snr: number;
  kind: string;
}

export interface SpectrumSignal {
  loMhz: number;
  hiMhz: number;
  kind: string;
  label: string;
  active: boolean;
}

export interface SpectrumData {
  firstMhz: number;
  binMhz: number;
  db: number[];
  carriers: SpectrumCarrier[];
  signals: SpectrumSignal[];
  atMhz: number;
  atWidthMhz: number;
  sweeps: number;
  empty: boolean;
}

interface RawCarrier {
  mhz?: number;
  width?: number;
  snr?: number;
  kind?: string;
}

interface RawSignal {
  lo_mhz?: number;
  hi_mhz?: number;
  kind?: string;
  label?: string;
  active?: boolean;
}

interface RawSpectrum {
  first_mhz?: number;
  bin_mhz?: number;
  db?: Array<number | null>;
  carriers?: RawCarrier[];
  signals?: RawSignal[];
  at_mhz?: number;
  at_width_mhz?: number;
  sweeps?: number;
}

export function emptySpectrum(): SpectrumData {
  return {
    firstMhz: 0,
    binMhz: 0,
    db: [],
    carriers: [],
    signals: [],
    atMhz: 0,
    atWidthMhz: 33,
    sweeps: 0,
    empty: true
  };
}

export function parseSpectrum(text: string): SpectrumData {
  let raw: RawSpectrum | null = null;
  try {
    raw = JSON.parse(text) as RawSpectrum | null;
  } catch (error) {
    return emptySpectrum();
  }
  if (raw === null) {
    return emptySpectrum();
  }
  const bin: number = finite(raw.bin_mhz);
  const values: Array<number | null> = raw.db ?? [];
  if (bin <= 0 || values.length === 0) {
    return emptySpectrum();
  }
  const db: number[] = [];
  let anyValue: boolean = false;
  for (let i = 0; i < values.length; i++) {
    const v: number | null = values[i];
    if (v === null || !Number.isFinite(v)) {
      db.push(Number.NaN);
    } else {
      db.push(v);
      anyValue = true;
    }
  }
  const carriers: SpectrumCarrier[] = [];
  const rawCarriers: RawCarrier[] = raw.carriers ?? [];
  for (let i = 0; i < rawCarriers.length; i++) {
    const c: RawCarrier = rawCarriers[i];
    carriers.push({
      mhz: finite(c.mhz),
      width: finite(c.width),
      snr: finite(c.snr),
      kind: c.kind ?? ''
    });
  }
  const signals: SpectrumSignal[] = [];
  const rawSignals: RawSignal[] = raw.signals ?? [];
  for (let i = 0; i < rawSignals.length; i++) {
    const s: RawSignal = rawSignals[i];
    const lo = finite(s.lo_mhz);
    const hi = finite(s.hi_mhz);
    const kind = s.kind ?? '';
    if (kind.length === 0 || !(hi > lo)) continue;
    signals.push({
      loMhz: lo,
      hiMhz: hi,
      kind: kind,
      label: s.label && s.label.length > 0 ? s.label : kind,
      active: s.active !== false
    });
  }
  return {
    firstMhz: finite(raw.first_mhz),
    binMhz: bin,
    db: db,
    carriers: carriers,
    signals: signals,
    atMhz: finite(raw.at_mhz),
    atWidthMhz: finite(raw.at_width_mhz, 33),
    sweeps: finite(raw.sweeps),
    empty: !anyValue
  };
}

export interface LatencyData {
  shownTop: number;
  shownBottom: number;
  shownSlow: number;
  expectedTop: number;
  expectedBottom: number;
  expectedSlow: number;
  queuedTop: number;
  queuedBottom: number;
  queuedSlow: number;
  refreshHz: number;
  front: boolean;
}

interface RawLatency {
  shown_top_ms?: number;
  shown_bottom_ms?: number;
  shown_slow_ms?: number;
  expected_top_ms?: number;
  expected_bottom_ms?: number;
  expected_slow_ms?: number;
  queued_top_ms?: number;
  queued_bottom_ms?: number;
  queued_slow_ms?: number;
  refresh_hz?: number;
  front?: boolean;
}

export function parseLatency(text: string): LatencyData {
  let raw: RawLatency | null = null;
  try {
    raw = JSON.parse(text) as RawLatency | null;
  } catch (error) {
    return {
      shownTop: 0,
      shownBottom: 0,
      shownSlow: 0,
      expectedTop: 0,
      expectedBottom: 0,
      expectedSlow: 0,
      queuedTop: 0,
      queuedBottom: 0,
      queuedSlow: 0,
      refreshHz: 0,
      front: false
    };
  }
  if (raw === null) {
    return {
      shownTop: 0,
      shownBottom: 0,
      shownSlow: 0,
      expectedTop: 0,
      expectedBottom: 0,
      expectedSlow: 0,
      queuedTop: 0,
      queuedBottom: 0,
      queuedSlow: 0,
      refreshHz: 0,
      front: false
    };
  }
  return {
    shownTop: finite(raw.shown_top_ms),
    shownBottom: finite(raw.shown_bottom_ms),
    shownSlow: finite(raw.shown_slow_ms),
    expectedTop: finite(raw.expected_top_ms),
    expectedBottom: finite(raw.expected_bottom_ms),
    expectedSlow: finite(raw.expected_slow_ms),
    queuedTop: finite(raw.queued_top_ms),
    queuedBottom: finite(raw.queued_bottom_ms),
    queuedSlow: finite(raw.queued_slow_ms),
    refreshHz: finite(raw.refresh_hz),
    front: raw.front === true
  };
}

export interface RecordingData {
  waiting: string;
  busy: string;
  doneS: number;
  totalS: number;
  writingOut: boolean;
  written: number;
  last: string;
  lastEnd: string;
}

interface RawRecording {
  waiting?: string;
  busy?: string;
  done_s?: number;
  total_s?: number;
  writing_out?: boolean;
  written?: number;
  last?: string;
  last_end?: string;
}

export function parseRecording(text: string): RecordingData {
  let raw: RawRecording | null = null;
  try {
    raw = JSON.parse(text) as RawRecording | null;
  } catch (error) {
    return { waiting: '', busy: '', doneS: 0, totalS: 0, writingOut: false, written: 0, last: '', lastEnd: '' };
  }
  if (raw === null) {
    return { waiting: '', busy: '', doneS: 0, totalS: 0, writingOut: false, written: 0, last: '', lastEnd: '' };
  }
  return {
    waiting: raw.waiting ?? '',
    busy: raw.busy ?? '',
    doneS: finite(raw.done_s),
    totalS: finite(raw.total_s),
    writingOut: raw.writing_out === true,
    written: finite(raw.written),
    last: raw.last ?? '',
    lastEnd: raw.last_end ?? ''
  };
}
