export const init: (logPath: string) => void;
export const openAsync: (fd: number, bus: number, address: number) => Promise<string>;
export const usb3SwitchAsync: (fd: number, bus: number, address: number) => Promise<string>;
export const closeAsync: () => Promise<void>;
export const superspeed: () => boolean;
export const scan: (preferHz: number, hdzero: boolean) => void;
export const watch: (hz: number, fresh: boolean, hdzero: boolean) => void;
export const idle: () => void;
export const sweep: (loHz: number, hiHz: number) => void;
export const spectrum: (loHz: number, hiHz: number) => string;
export const streamTest: (rateSel: number, seconds: number) => void;
export const setWatchRate: (rateSel: number, fallsBack: boolean) => boolean;
export const setGain: (db: number) => boolean;
export const setDiversity: (mode: number) => void;
export const setBlindSpotRepair: (on: boolean) => void;
export const setOffsetTuning: (on: boolean) => boolean;
export const setPicture: (
  comb: boolean,
  smoothLines: boolean,
  holdFrames: number,
  strips: boolean,
  autoLevels: boolean,
  noiseFilter: boolean,
  weakSignal: boolean
) => void;
export const pictureGeneration: () => number;
export const latency: () => string;
export const setView: (
  aspect: number,
  fit: number,
  scale: number,
  stereo: boolean,
  eyeShift: number,
  offsetX: number,
  offsetY: number
) => void;
export const setBackdrop: (on: boolean, now: boolean) => void;
export const setPreview: (left: number, top: number, right: number, bottom: number, radius: number) => void;
export const setCardLabel: (label: string) => void;
export const record: (seconds: number, prefix: string, samplesFd?: number) => void;
export const recording: () => string;
export const status: () => string;
export const setSurface: (surfaceId: bigint | null) => void;
export const redraw: () => void;
export const setDisplayRefresh: (hz: number) => void;
export const testCard: (on: boolean) => void;
export const setOsdFontFd: (fd: number, offset?: number, length?: number) => boolean;
export const setOsd: (on: boolean) => void;
export const setHdzHide: (on: boolean) => void;
export const setDebugEnv: (key: string, value: string) => void;
export const holdPicture: (ms: number) => void;
export const log: (msg: string) => void;

export const startRecording: (path: string, width: number, height: number, outWidth: number, outHeight: number,
  fps: number, bitrate: number, hevc: boolean, osd: boolean, mic: boolean) => boolean;
export const stopRecording: () => Promise<void>;
export const recordingEnded: () => boolean;
export const recordingError: () => string;
export const recordingMicFailed: () => boolean;
export const encoderRange: (width: number, height: number, fps: number, hevc: boolean) => number[];
