import { Defaults, BANDS, DJI, HDZ_TITLES, HDZ_SNAP_MHZ, SAME_CHANNEL_MHZ, SCALE_MIN } from '../generated/Upstream';
import { BuildInfo } from '../generated/BuildInfo';
import { fileIo as fs, statfs } from '@kit.CoreFileKit';
import { Bars, Segments, Setting, SectionHeader, SwitchRow, Pill, InfoFigure, PANEL, INK, TEXT, DETAIL, FILL, EDGE, LIVE } from './Controls';
import { drawSpectrum, markers, spanFor, SYSTEMS, djiMarker, wifiSignals } from '../model/Spectrum';
import { Dvr, QUALITY } from '../media/Dvr';
import { CaptureResult, CaptureZip, writeLogFile } from '../media/Capture';
import { listFiles, openFiles } from '../media/Files';
import { About } from './About';
import { abilityAccessCtrl, bundleManager, common, Permissions } from '@kit.AbilityKit';
import { batteryInfo, deviceInfo, SuppressWarnings, SuppressWarningsType, systemDateTime, thermal } from '@kit.BasicServicesKit';
import { resourceManager } from '@kit.LocalizationKit';
import { displaySync } from '@kit.ArkGraphics2D';
import { display, window, LengthMetrics } from '@kit.ArkUI';
import fpvmonitor from 'libfpvmonitor.so';
import { Settings, UsbMode } from '../model/Settings';
import {
  hdzChannelAt,
  bandIndex,
  channelAt,
  Channel,
  bandTitle,
  channelLabel,
  channelsOf,
  hdzChannels
} from '../model/Channels';
import {
  LatencyData,
  PilotInfo,
  RadioStatus,
  RecordingData,
  SpectrumData,
  SpectrumCarrier,
  SpectrumSignal,
  emptySpectrum,
  emptyStatus,
  parseLatency,
  parseRecording,
  parseSpectrum,
  parseStatus
} from '../model/RadioStatus';
import { LinkState, UsbLink } from '../usb/UsbLink';
import { UsbCheck, UsbCheckKind, UsbCheckState, emptyUsbCheckState } from '../model/UsbCheck';
import {
  KeepingUp,
  Level,
  Levels,
  PhoneReading,
  WatchFigures,
  WatchInfo,
  sharePercent,
  signedMhz,
  wholeNumber
} from '../model/WatchInfo';
import {
  InTheWay,
  LastSweep,
  Rating,
  WayKind,
  inTheWay,
  ratingOf
} from '../model/ChannelRating';

const TAB_TITLES: Resource[] = [
  $r('app.string.fpv_tab_channel'),
  $r('app.string.fpv_tab_spectrum'),
  $r('app.string.fpv_tab_view'),
  $r('app.string.fpv_tab_picture'),
  $r('app.string.fpv_tab_signal'),
  $r('app.string.fpv_tab_dvr'),
  $r('app.string.tab_about')
];
const PREVIEW_RADIUS: number = 14;
// Match Screen::kInsetSeconds so the menu and the native picture crossfade together.
const ZOOM_DURATION_MS: number = 280;
const CONTROLS_TIMEOUT_MS: number = 3000;
const INFO_FADE_MS: number = 500;
const FULLSCREEN_CONTROLS_CLEARANCE: number = 60;
const RAIL_PADDING: number = 8;
const TAB_GAP: number = 4;
const WARN: string = '#FFB648';
const ERROR: string = '#FF7070';
const TEXT_2: string = '#96FFFFFF';
const FIT_DETAIL: Resource[] = [$r('app.string.fpv_scaling_fit_detail'), $r('app.string.fpv_scaling_stretch_detail'), $r('app.string.fpv_scaling_crop_detail')];
const BAND_LABELS: string[] = BANDS.map(b => b.code);
const KEEP_CHOICES: number[] = [0, 1, 5, 20];
const MIC_PERMISSION: Permissions = 'ohos.permission.MICROPHONE';

interface FormatParts {
  name: string;
  unit: string;
}

class PlayerController extends XComponentController {
  onSurfaceCreated(surfaceId: string): void {
    fpvmonitor.log('surface: created id=' + surfaceId);
    fpvmonitor.setSurface(BigInt(surfaceId));
  }

  onSurfaceChanged(_surfaceId: string, _rect: SurfaceRect): void {
    fpvmonitor.redraw();
  }

  onSurfaceDestroyed(_surfaceId: string): void {
    fpvmonitor.log('surface: destroyed');
    fpvmonitor.setSurface(null);
  }
}

function emptyLatency(): LatencyData {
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

function emptyRecording(): RecordingData {
  return { waiting: '', busy: '', doneS: 0, totalS: 0, writingOut: false, written: 0, last: '', lastEnd: '' };
}

function brightnessLevel(level: number): number {
  const v: number = Math.max(0, Math.min(1, level));
  const hlg: number = v <= 0.5 ? (v / 0.5) * (v / 0.5) :
    Math.exp((v - 0.55991073) / 0.17883277) + 0.28466892;
  return Math.max(0, Math.min(1, hlg / 12));
}

function oneDecimal(value: number): string {
  return Number.isFinite(value) ? value.toFixed(1) : '0.0';
}

function zeroDecimal(value: number): string {
  return Number.isFinite(value) ? Math.round(value).toString() : '0';
}

function recordingTime(seconds: number): string {
  const hours = Math.floor(seconds / 3600);
  const minutes = Math.floor(seconds / 60) % 60;
  const prefix = hours > 0 ? hours.toString().padStart(2, '0') + ':' : '';
  return prefix + minutes.toString().padStart(2, '0') + ':' + (seconds % 60).toString().padStart(2, '0');
}

function twoDigits(value: number): string {
  return value.toString().padStart(2, '0');
}

function timestampName(date: Date): string {
  return date.getFullYear().toString().padStart(4, '0') + twoDigits(date.getMonth() + 1) +
    twoDigits(date.getDate()) + '-' + twoDigits(date.getHours()) + twoDigits(date.getMinutes()) +
    twoDigits(date.getSeconds());
}

function captureStamp(date: Date): string {
  return 'rec-' + timestampName(date);
}

function fileExists(path: string): boolean {
  try {
    return fs.accessSync(path);
  } catch (error) {
    return false;
  }
}

function ensureDirectory(path: string): void {
  try {
    if (!fs.accessSync(path)) fs.mkdirSync(path, true);
  } catch (error) {
    fpvmonitor.log('Directory unavailable ' + path + ': ' + String(error));
  }
}

function freeSpace(path: string): number {
  try {
    return statfs.getFreeSizeSync(path);
  } catch (error) {
    fpvmonitor.log('Free space unavailable ' + path + ': ' + String(error));
    return 0;
  }
}

@Entry
@Component
struct Index {
  private controller: PlayerController = new PlayerController();
  private canvasSettings: RenderingContextSettings = new RenderingContextSettings(true);
  private canvasContext: CanvasRenderingContext2D = new CanvasRenderingContext2D(this.canvasSettings);
  private canvasReady: boolean = false;
  private context: common.UIAbilityContext | null = null;
  private settings: Settings | null = null;
  private link: UsbLink | null = null;
  private pollTimer: number = -1;
  private controlsTimer: number = -1;
  private refresh: displaySync.DisplaySync = displaySync.create();
  private mainWindow: window.Window | null = null;
  private pollErrorLogged: boolean = false;
  private pageVisible: boolean = false;
  private runtimeStarted: boolean = false;
  private figures: WatchFigures = new WatchFigures();
  private keepingUp: KeepingUp = new KeepingUp();
  private usbCheck: UsbCheck | null = null;
  private phoneReadAt: number = 0;
  private sweepMemory: LastSweep = new LastSweep();

  @StorageProp('uiLanguage') @Watch('refreshLanguage') uiLanguage: string = '';
  @StorageProp('cutoutInsetLeft') cutoutInsetLeft: number = 0;
  @StorageProp('cutoutInsetRight') cutoutInsetRight: number = 0;
  @State menuOpen: boolean = true;
  @State controlsVisible: boolean = false;
  private controlsHovered: boolean = false;
  private isDesktop: boolean = false;
  private isLargeScreen: boolean = false;
  @State tab: number = 0;
  @State linkState: LinkState = LinkState.NO_ADAPTER;
  @State linkMessage: ResourceStr = '';
  @State linkCause: string = '';
  @State usb2: boolean = false;
  @State status: RadioStatus = emptyStatus();
  @State latency: LatencyData = emptyLatency();
  @State spectrum: SpectrumData = emptySpectrum();
  @State recording: RecordingData = emptyRecording();
  @State packing: boolean = false;
  @State info: WatchInfo | null = null;
  @State phoneReading: PhoneReading | null = null;
  @State rootW: number = 0;
  @State rootH: number = 0;
  private capturePrefix: string = '';
  private captureZip: CaptureZip | null = null;
  @State sweepOn: boolean = false;
  @State testCardOn: boolean = false;
  @State developer: boolean = false;
  @State iqLength: number = 0;
  @State repeatCapture: boolean = false;
  @State captureSeriesActive: boolean = false;
  @State captureSeriesNth: number = 0;
  @State captureNextAt: number = 0;
  @State captureLastSaved: string = '';
  @State captureOver: number = 0;
  private captureOverUntil: number = 0;
  @State usbCheckState: UsbCheckState = emptyUsbCheckState();
  @State peek: number = 0;
  @State cardHeight: number = 350;
  @State menuWidth: number = 800;
  @Provide panelWidth: number = 560;
  @Provide spacious: boolean = false;
  private readonly titleButtonChanged = (rect: window.TitleButtonRect): void => {
    this.titleButtonHeight = rect.height;
  };
  @State titleButtonHeight: number = 0;
  private surfaceX: number = 0;
  private surfaceY: number = 0;
  private previewX: number = 0;
  private previewY: number = 0;
  private previewW: number = 0;
  private previewH: number = 0;
  private previewMeasured: boolean = false;
  @State recordingVideo: boolean = false;
  @State recordingSeconds: number = 0;
  private recordingStartedAt: number = 0;
  @State saving: boolean = false;
  @State clips: string = '';
  @State qualityText: string = '';
  @State hz: number = 0;
  @State customValue: string = '';
  @State editingRate: boolean = false;
  @State choosingQuality: boolean = false;
  @State choosingKeep: boolean = false;
  @State editingKeep: boolean = false;
  @State keepValue: string = '';
  @State noVideo: boolean = false;
  private dvr?: Dvr;
  private lastStandard: string = '';
  private recordedStandard: string = '';
  private standardSince: number = 0;
  private outageSince: number = 0;
  @State feed: number = 0;
  private videoDir: string = '';
  private filesDir: string = '';
  private scroller: Scroller = new Scroller();
  private captureNames: Set<string> = new Set();
  private lastStatusText: string = '';
  private lastLatencyText: string = '';
  private lastRecordingText: string = '';
  private lastInfoText: string = '';
  private lastPhoneText: string = '';



  @State channelMhz: number = Defaults.channelMhz;
  @State band: string = Defaults.band;
  @State hdzero: boolean = Defaults.hdzero;
  @State wide: boolean = Defaults.wide;
  @State hdzWide: boolean = Defaults.hdzWide;
  @State fit: number = Defaults.fit;
  @State pictureScale: number = Defaults.scale;
  @State goggles: boolean = Defaults.goggles;
  @State infoDetail: number = Defaults.infoDetail;
  @State gogglesScale: number = Defaults.gogglesScale;
  @State eyeSpacing: number = Defaults.eyeSpacing;
  @State eyeOffsetX: number = Defaults.eyeOffsetX;
  @State eyeOffsetY: number = Defaults.eyeOffsetY;
  @State brightnessSet: boolean = Defaults.brightnessSet;
  @State pictureBrightness: number = Defaults.brightness;
  @State comb: boolean = Defaults.comb;
  @State smoothLines: boolean = Defaults.smoothLines;
  @State holdFrames: number = 2;
  @State autoLevels: boolean = Defaults.autoLevels;
  @State noiseFilter: boolean = Defaults.noiseFilter;
  @State weakSignal: boolean = Defaults.weakSignal;
  @State vsync: boolean = Defaults.vsync;
  @State osd: boolean = Defaults.osd;
  @State hdzHide: boolean = Defaults.hdzHide;
  @State sampleRate: number = Defaults.sampleRate;
  @State usbMode: number = UsbMode.AUTO;
  @State diversityMode: number = Defaults.diversityMode;
  @State offsetTune: boolean = Defaults.offsetTune;
  @State blindSpotRepair: boolean = Defaults.blindSpotRepair;
  @State gainAuto: boolean = Defaults.gainAuto;
  @State gainDb: number = Defaults.gainDb;
  @State captureButton: boolean = false;
  @State spectrumSystem: number = Defaults.spectrumSystem;

  @State maxScreenHz: boolean = Defaults.maxScreenHz;
  @State autoRecord: boolean = Defaults.autoRecord;
  @State dvrOsd: boolean = Defaults.dvrOsd;
  @State dvrMic: boolean = Defaults.dvrMic;
  @State quality: number = Defaults.quality;
  @State bitrate: number = Defaults.bitrate;
  @State dvrKeepGb: number = Defaults.dvrKeepGb;
  @State djiModel: number = Defaults.djiModel;
  @State analogSectionOpen: boolean = false;
  @State hdzSectionOpen: boolean = false;
  @State overloaded: boolean = false;
  private micChecking: boolean = false;

  aboutToAppear(): void {
    this.isDesktop = deviceInfo.deviceType === '2in1';
    this.isLargeScreen = deviceInfo.deviceType !== 'phone';
    this.context = this.getUIContext().getHostContext() as common.UIAbilityContext;
  }

  onPageShow(): void {
    this.pageVisible = true;
    this.startRuntime();
    this.resumeRuntime();
  }

  onPageHide(): void {
    this.pageVisible = false;
    this.applyKeepScreenOn();
    if (!this.runtimeStarted) return;
    this.usbCheck?.left();
    this.captureSeriesActive = false;
    this.hideControls();
    this.refresh.stop();
    clearInterval(this.pollTimer);
    this.pollTimer = -1;
    this.recordedStandard = '';
    this.stopVideo();
    if (this.testCardOn) this.toggleTestCard();
    this.link?.stop();
    this.figures.clear();
    this.info = null;
    this.lastInfoText = '';
  }

  private startRuntime(): void {
    if (this.runtimeStarted || this.context === null) return;
    this.runtimeStarted = true;
    fpvmonitor.init(this.context.filesDir + '/fpvmonitor.log');
    fpvmonitor.log('start, fpvMONITOR ' + BuildInfo.VERSION + ' ' + BuildInfo.COMMIT + ', ' +
      deviceInfo.manufacture + ' ' + deviceInfo.productModel + ' HarmonyOS ' + deviceInfo.osFullName);
    this.videoDir = this.context.filesDir + '/Movies/fpvMONITOR';
    this.filesDir = this.context.filesDir + '/Download/fpvMONITOR';
    for (const dir of [this.videoDir, this.filesDir]) {
      ensureDirectory(dir);
    }
    this.dvr = new Dvr(this.context, this.videoDir);
    this.settings = new Settings(this.context);
    this.loadSettings();
    this.dvr.prepare();
    this.syncQuality();
    this.loadOsdFont();
    this.applyPicture();
    this.applySignal();
    this.applyView();
    this.showChannel();
    fpvmonitor.setBackdrop(true, true);
    window.getLastWindow(this.context).then((win: window.Window) => {
      this.mainWindow = win;
      try {
        this.titleButtonHeight = win.getTitleButtonRect().height;
        win.on('windowTitleButtonRectChange', this.titleButtonChanged);
      } catch {
      }
      this.applyBrightness();
      this.applyKeepScreenOn();
    }).catch(() => {
    });
    const context = this.context;
    const settings = this.settings;
    if (settings !== null) {
      this.link = new UsbLink(settings, {
        onLinkChanged: () => {
          this.onLinkChanged();
        },
        onRadioUp: () => {
          this.onRadioUp();
        }
      });
    }
    if (context !== null && settings !== null) {
      this.usbCheck = new UsbCheck(context, settings, {
        link: () => this.link,
        phone: () => this.phoneReading,
        log: (message: string) => {
          fpvmonitor.log(message);
        },
        directory: () => this.captureDirectory(),
        logPath: () => context.filesDir + '/fpvmonitor.log',
        onState: (state: UsbCheckState) => {
          this.usbCheckState = state;
        },
        onFinished: () => {
          this.onUsbCheckFinished();
        }
      });
    }
  }

  private resumeRuntime(): void {
    if (!this.runtimeStarted) return;
    this.applyKeepScreenOn();
    this.checkMicPermission();
    this.matchRefresh();
    this.dvr?.prepareDownloads().then(() => {
      this.syncClips();
    });
    if (AppStorage.get<boolean>('testcard') && !this.testCardOn) this.toggleTestCard();
    this.link?.start();
    if (this.pollTimer < 0) this.pollTimer = setInterval(() => this.poll(), 250);
    this.poll();
  }

  aboutToDisappear(): void {
    try {
      this.mainWindow?.off('windowTitleButtonRectChange', this.titleButtonChanged);
    } catch {
    }
    this.onPageHide();
    this.closeCapture();
  }

  private closeCapture(): void {
    this.captureSeriesActive = false;
    if (this.recording.waiting) {
      fpvmonitor.record(0, '');
    }
    const zip = this.captureZip;
    this.captureZip = null;
    this.capturePrefix = '';
    this.captureSeriesNth = 0;
    if (zip !== null) zip.drop();
  }

  onBackPress(): boolean {
    if (this.editingRate || this.choosingQuality || this.choosingKeep || this.editingKeep) {
      this.choosingQuality = false;
      this.choosingKeep = false;
      this.editingKeep = false;
      this.editingRate = false;
      return true;
    }
    if (this.menuOpen) return false;
    this.openMenu();
    return true;
  }

  private loadSettings(): void {
    if (this.settings === null) {
      return;
    }
    const s: Settings = this.settings;
    this.maxScreenHz = s.maxScreenHz;
    this.autoRecord = s.autoRecord;
    this.dvrOsd = s.dvrOsd;
    this.dvrMic = s.dvrMic;
    this.quality = s.quality;
    this.bitrate = s.bitrate;
    this.dvrKeepGb = s.dvrKeepGb;
    this.djiModel = Math.max(0, Math.min(s.djiModel, DJI.length - 1));
    this.channelMhz = s.channelMhz;
    this.band = s.band;
    this.hdzero = s.hdzero;
    this.wide = s.wide;
    this.hdzWide = s.hdzWide;
    this.fit = s.fit;
    this.pictureScale = s.scale;
    this.goggles = s.goggles;
    this.infoDetail = s.infoDetail;
    this.gogglesScale = s.gogglesScale;
    this.eyeSpacing = s.eyeSpacing;
    this.eyeOffsetX = s.eyeOffsetX;
    this.eyeOffsetY = s.eyeOffsetY;
    this.brightnessSet = s.brightnessSet;
    this.pictureBrightness = s.brightness;
    this.comb = s.comb;
    this.smoothLines = s.smoothLines;
    this.holdFrames = s.holdFrames;
    this.autoLevels = s.autoLevels;
    this.noiseFilter = s.noiseFilter;
    this.weakSignal = s.weakSignal;
    this.vsync = s.vsync;
    this.osd = s.osd;
    this.hdzHide = s.hdzHide;
    this.sampleRate = s.sampleRate;
    this.usbMode = s.usbMode;
    this.diversityMode = s.diversityMode;
    this.offsetTune = s.offsetTune;
    this.blindSpotRepair = s.blindSpotRepair;
    this.gainAuto = s.gainAuto;
    this.gainDb = s.gainDb;
    this.captureButton = s.captureButton;
    this.spectrumSystem = s.spectrumSystem;
  }

  private persistSettings(): void {
    if (this.settings === null) {
      return;
    }
    const s: Settings = this.settings;
    s.maxScreenHz = this.maxScreenHz;
    s.autoRecord = this.autoRecord;
    s.dvrOsd = this.dvrOsd;
    s.dvrMic = this.dvrMic;
    s.quality = this.quality;
    s.bitrate = this.bitrate;
    s.dvrKeepGb = this.dvrKeepGb;
    s.djiModel = this.djiModel;
    s.channelMhz = this.channelMhz;
    s.band = this.band;
    s.hdzero = this.hdzero;
    s.wide = this.wide;
    s.hdzWide = this.hdzWide;
    s.fit = this.fit;
    s.scale = this.pictureScale;
    s.goggles = this.goggles;
    s.infoDetail = this.infoDetail;
    s.gogglesScale = this.gogglesScale;
    s.eyeSpacing = this.eyeSpacing;
    s.eyeOffsetX = this.eyeOffsetX;
    s.eyeOffsetY = this.eyeOffsetY;
    s.brightnessSet = this.brightnessSet;
    s.brightness = this.pictureBrightness;
    s.comb = this.comb;
    s.smoothLines = this.smoothLines;
    s.holdFrames = this.holdFrames;
    s.autoLevels = this.autoLevels;
    s.noiseFilter = this.noiseFilter;
    s.weakSignal = this.weakSignal;
    s.vsync = this.vsync;
    s.osd = this.osd;
    s.hdzHide = this.hdzHide;
    s.sampleRate = this.sampleRate;
    s.usbMode = this.usbMode;
    s.diversityMode = this.diversityMode;
    s.offsetTune = this.offsetTune;
    s.blindSpotRepair = this.blindSpotRepair;
    s.gainAuto = this.gainAuto;
    s.gainDb = this.gainDb;
    s.captureButton = this.captureButton;
    s.spectrumSystem = this.spectrumSystem;
    s.save();
  }

  private micAllowed(): boolean {
    try {
      const context = this.context;
      if (context === null) return false;
      const manager = abilityAccessCtrl.createAtManager();
      return manager.checkAccessTokenSync(context.applicationInfo.accessTokenId, MIC_PERMISSION) ===
        abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED;
    } catch (error) {
      return false;
    }
  }

  private checkMicPermission(): void {
    if (this.settings === null || !this.settings.dvrMic || this.micAllowed()) return;
    this.settings.dvrMic = false;
    this.dvrMic = false;
    this.settings.save();
    fpvmonitor.log('DVR: microphone not allowed');
    this.toast($r('app.string.fpv_dvr_mic_not_allowed'));
  }

  private setDvrMic(on: boolean): void {
    if (!on) {
      this.dvrMic = false;
      this.persistSettings();
      return;
    }
    this.dvrMic = true;
    if (this.micAllowed()) {
      this.persistSettings();
      fpvmonitor.log('DVR: microphone on');
      return;
    }
    if (this.micChecking) return;
    const context = this.context;
    if (context === null) {
      this.dvrMic = false;
      this.persistSettings();
      return;
    }
    this.micChecking = true;
    abilityAccessCtrl.createAtManager().requestPermissionsFromUser(context, [MIC_PERMISSION])
      .then((result) => {
        this.micChecking = false;
        const allowed: boolean = result.authResults.length > 0 && result.authResults[0] === 0;
        this.dvrMic = allowed;
        this.persistSettings();
        fpvmonitor.log('DVR: microphone ' + (allowed ? 'on' : 'not allowed'));
        if (!allowed) this.toast($r('app.string.fpv_dvr_mic_not_allowed'));
      })
      .catch(() => {
        this.micChecking = false;
        this.dvrMic = false;
        this.persistSettings();
        fpvmonitor.log('DVR: microphone not allowed');
        this.toast($r('app.string.fpv_dvr_mic_not_allowed'));
      });
  }

  private loadOsdFont(): void {
    try {
      const context: common.UIAbilityContext | null = this.context;
      if (context === null) {
        return;
      }
      const raw: resourceManager.RawFileDescriptor =
        context.resourceManager.getRawFdSync('osd/BTFL_000.bmp');
      const ok: boolean = fpvmonitor.setOsdFontFd(raw.fd, raw.offset, raw.length);
      context.resourceManager.closeRawFdSync('osd/BTFL_000.bmp');
      if (!ok) {
        fpvmonitor.log('osd: font not taken');
      }
    } catch (error) {
      fpvmonitor.log('osd: cannot load font');
    }
  }

  private onLinkChanged(): void {
    if (this.link === null) {
      return;
    }
    this.linkState = this.link.state;
    this.linkMessage = this.link.message;
    this.linkCause = this.link.cause;
    this.usb2 = this.link.usb2;
    if (this.linkState !== LinkState.RUNNING) {
      this.usb2 = false;
      this.lastStatusText = '';
      this.lastLatencyText = '';
      this.lastRecordingText = '';
      this.usbCheck?.linkChanged();
      this.spectrum = emptySpectrum();
      this.status = emptyStatus();
      this.figures.clear();
      this.info = null;
      this.lastInfoText = '';
      this.sweepOn = false;
      this.recordedStandard = '';
      this.stopVideo();
      if (!this.menuOpen && this.link.started) this.openMenu();
    }
  }

  private onRadioUp(): void {
    this.usb2 = this.link?.usb2 ?? false;
    this.lastStatusText = '';
    this.lastLatencyText = '';
    this.lastRecordingText = '';
    this.lastInfoText = '';
    this.keepingUp.radioUp();
    this.applyPicture();
    this.applySignal();
    this.applyView();
    this.showChannel();
    this.loadOsdFont();
    if (this.testCardOn) this.toggleTestCard();
    if (this.usbCheck?.isRunning()) {
      this.usbCheck.radioUp();
      return;
    }
    if (this.menuOpen && this.tab === 1) {
      this.startSweep();
      return;
    }
    if (this.channelMhz > 0) {
      this.tune(true);
    } else {
      this.startScan();
    }
  }

  private onUsbCheckFinished(): void {
    if (!this.pageVisible || this.linkState !== LinkState.RUNNING) return;
    this.applySignal();
    if (this.menuOpen && this.tab === 1) {
      this.startSweep();
    } else if (this.channelMhz > 0) {
      this.tune(true);
    } else {
      this.startScan();
    }
  }

  private poll(): void {
    try {
      const statusText = fpvmonitor.status();
      const st: RadioStatus = parseStatus(statusText);
      if (statusText !== this.lastStatusText) {
        this.lastStatusText = statusText;
        this.status = st;
      }
      this.usbCheck?.note(st);
      this.link?.check(st);
      if (this.status.mode === 'scan' && st.mode !== 'scan') {
        this.noVideo = st.pilots.length === 0;
        if (st.mode === 'watch' && st.watchHz > 0) {
          this.followSignal(st.watchHz / 1000000, st.hdzero);
        }
        if (this.menuOpen && this.tab === 1) this.startSweep();
      }
      st.pilots.sort((a: PilotInfo, b: PilotInfo) => b.snr - a.snr);
      const now: number = Date.now();
      this.overloaded = this.keepingUp.update(st, st.mode === 'watch', now);
      this.usbCheck?.poll();
      if (now - this.phoneReadAt >= 2000) {
        this.phoneReadAt = now;
        const nextPhone = this.readPhone();
        const phoneText = JSON.stringify(nextPhone);
        if (phoneText !== this.lastPhoneText) {
          this.lastPhoneText = phoneText;
          this.phoneReading = nextPhone;
        }
      }
      if (st.mode === 'watch' && st.watchHz > 0) {
        const on = channelAt(st.watchHz / 1000000, this.band);
        const mhz = on !== null ? on.mhz :
          (this.channelMhz > 0 ? this.channelMhz : Math.round(st.watchHz / 1000000));
        const nextInfo = this.figures.update(st, on !== null ? on.name : null, mhz, this.phoneReading, now);
        const infoText = JSON.stringify(nextInfo);
        if (infoText !== this.lastInfoText) {
          this.lastInfoText = infoText;
          this.info = nextInfo;
        }
      } else {
        this.figures.clear();
        this.info = null;
        this.lastInfoText = '';
      }
      this.updateVideo();
      const currentHz = display.getDefaultDisplaySync().refreshRate;
      if (this.hz !== currentHz) {
        this.hz = currentHz;
        fpvmonitor.setDisplayRefresh(currentHz);
      }
      const latencyText = fpvmonitor.latency();
      if (latencyText !== this.lastLatencyText) {
        this.lastLatencyText = latencyText;
        this.latency = parseLatency(latencyText);
      }
      const recordingText = fpvmonitor.recording();
      if (recordingText !== this.lastRecordingText) {
        this.lastRecordingText = recordingText;
        this.recording = parseRecording(recordingText);
      }
      this.checkCapture();
      this.checkCaptureSeries();
      if (this.captureOver !== 0 && now >= this.captureOverUntil) {
        this.captureOver = 0;
      }
      if (this.linkState === LinkState.RUNNING && this.menuOpen && this.tab === 1 && this.sweepOn) {
        const span: number[] = spanFor(this.spectrumSystem, this.band);
        const nextSpectrum = parseSpectrum(fpvmonitor.spectrum(span[0] * 1000000, span[1] * 1000000));
        this.spectrum = nextSpectrum;
        this.sweepMemory.note(nextSpectrum, now);
        this.drawSpectrum();
      }
      this.pollErrorLogged = false;
    } catch (error) {
      if (!this.pollErrorLogged) {
        this.pollErrorLogged = true;
        fpvmonitor.log('poll: status update failed');
      }
    }
  }

  private applyPicture(): void {
    fpvmonitor.setPicture(this.comb, this.smoothLines, this.holdFrames, !this.vsync, this.autoLevels, this.noiseFilter,
      this.weakSignal);
    fpvmonitor.setOsd(this.osd);
    fpvmonitor.setHdzHide(this.hdzHide);
  }

  private applySignal(): boolean {
    const rateSel: number = this.sampleRate === 2 ? 2 : 1;
    const fallsBack: boolean = this.sampleRate !== 1;
    const rateChanged: boolean = fpvmonitor.setWatchRate(rateSel, fallsBack);
    const gainChanged: boolean = fpvmonitor.setGain(this.gainAuto ? -1.0 : this.gainDb);
    fpvmonitor.setDiversity(this.diversityMode);
    fpvmonitor.setBlindSpotRepair(this.blindSpotRepair);
    const offsetChanged: boolean = fpvmonitor.setOffsetTuning(this.offsetTune);
    return rateChanged || gainChanged || offsetChanged;
  }

  @SuppressWarnings({ rules: [SuppressWarningsType.SYSCAP] })
  private readPhone(): PhoneReading | null {
    try {
      const present = batteryInfo.isBatteryPresent;
      const soc = present ? batteryInfo.batterySOC : Number.NaN;
      const temp = present ? batteryInfo.batteryTemperature : Number.NaN;
      let level = 0;
      try {
        const raw = thermal.getLevel();
        level = raw <= 1 ? 0 : raw - 1;
      } catch (error) {
      }
      return {
        batteryPct: Number.isFinite(soc) && soc >= 0 && soc <= 100 ? Math.round(soc) : null,
        batteryC: Number.isFinite(temp) && temp >= -500 && temp <= 2000 ? temp / 10 : null,
        thermal: level
      };
    } catch (error) {
      return null;
    }
  }

  private videoAspect(): number {
    return (this.hdzero ? this.hdzWide : this.wide) ? 16 / 9 : 4 / 3;
  }

  private applyView(): void {
    fpvmonitor.setView(
      this.videoAspect(),
      this.fit,
      this.goggles ? this.gogglesScale : this.pictureScale,
      this.goggles,
      this.eyeSpacing * 0.08,
      this.eyeOffsetX * 0.1,
      this.eyeOffsetY * 0.2
    );
  }

  @SuppressWarnings({ rules: [SuppressWarningsType.SYSCAP] })
  private applyBrightness(): void {
    if (this.mainWindow === null) {
      return;
    }
    let value: number = -1;
    if ((!this.menuOpen || this.peek !== 0) && this.brightnessSet) {
      value = brightnessLevel(this.pictureBrightness);
    }
    this.mainWindow.setWindowBrightness(value).catch(() => {
    });
  }

  @SuppressWarnings({ rules: [SuppressWarningsType.SYSCAP] })
  private applyKeepScreenOn(): void {
    if (this.mainWindow === null) {
      return;
    }
    this.mainWindow.setWindowKeepScreenOn(this.pageVisible).catch(() => {
    });
  }

  private onViewChanged(): void {
    this.persistSettings();
    this.applyView();
    this.applyBrightness();
  }

  private matchRefresh(): void {
    try {
      this.refresh.stop();
      if (!this.maxScreenHz) return;
      const screen = display.getDefaultDisplaySync();
      const hz = Math.max(screen.refreshRate, ...(screen.supportedRefreshRates ?? []));
      if (hz > 0) {
        this.refresh.setExpectedFrameRateRange({ min: hz, max: hz, expected: hz });
        this.refresh.start();
      }
    } catch (error) {
      fpvmonitor.log('Display refresh unavailable: ' + String(error));
    }
  }

  private onPictureChanged(): void {
    this.persistSettings();
    this.applyPicture();
  }

  private onSignalChanged(): void {
    this.persistSettings();
    const changed: boolean = this.applySignal();
    if (changed && this.status.mode === 'watch') {
      this.tune(false);
    }
  }

  private showChannel(): void {
    const channel = this.channelMhz > 0 ? channelAt(this.channelMhz, this.band) : null;
    const label = channel !== null ? channel.name : (this.channelMhz > 0 ? Math.round(this.channelMhz).toString() : '');
    fpvmonitor.setCardLabel(this.hdzero && channel !== null ? 'HDZero ' + label : label);
  }

  private testing(): boolean {
    return this.usbCheck?.isRunning() ?? false;
  }

  private currentChannels(): Channel[] {
    return this.hdzero ? hdzChannels(this.band) : channelsOf(this.band);
  }

  private channelHz(): number {
    if (this.channelMhz <= 0) {
      return 0;
    }
    let bestHz: number = this.channelMhz * 1000000;
    let bestSnr: number = -1000000;
    for (let i = 0; i < this.status.pilots.length; i++) {
      const p = this.status.pilots[i];
      if (p.hdz === this.hdzero && Math.abs(p.mhz - this.channelMhz) < 4 && p.snr > bestSnr) {
        bestSnr = p.snr;
        bestHz = p.mhz * 1000000;
      }
    }
    return bestHz;
  }

  private tune(fresh: boolean): void {
    if (this.linkState !== LinkState.RUNNING || this.testing()) {
      return;
    }
    const hz: number = this.channelHz();
    if (hz <= 0) {
      return;
    }
    if (fresh) {
      this.recordedStandard = '';
      this.stopVideo();
    }
    this.sweepOn = false;
    fpvmonitor.watch(hz, fresh, this.hdzero);
  }

  private startScan(): void {
    if (this.linkState !== LinkState.RUNNING || this.testing()) {
      return;
    }
    this.sweepOn = false;
    this.recordedStandard = '';
    this.stopVideo();
    this.noVideo = false;
    fpvmonitor.scan(this.channelHz(), this.hdzero);
  }

  private startSweep(): void {
    if (this.linkState !== LinkState.RUNNING || this.testing()) {
      return;
    }
    const span: number[] = spanFor(this.spectrumSystem, this.band);
    this.recordedStandard = '';
    this.stopVideo();
    fpvmonitor.sweep(span[0] * 1000000, span[1] * 1000000);
    this.sweepOn = true;
    this.spectrum = emptySpectrum();
  }

  private stopSweep(): void {
    if (!this.sweepOn) {
      return;
    }
    this.sweepOn = false;
    if (this.linkState === LinkState.RUNNING) {
      if (this.channelMhz > 0) {
        this.tune(true);
      } else {
        fpvmonitor.idle();
      }
    }
  }

  private selectTab(index: number): void {
    if (index === this.tab) return;
    this.scroller.scrollTo({ xOffset: 0, yOffset: 0 });
    if (index === 5) {
      this.syncClips();
      this.syncQuality();
    }
    const wasSpectrum: boolean = this.tab === 1;
    this.tab = index;
    if (wasSpectrum && index !== 1) {
      this.stopSweep();
    }
    if (index === 1 && this.status.mode !== 'scan' && this.linkState === LinkState.RUNNING) {
      this.startSweep();
    }
  }

  private chooseChannel(channel: Channel): void {
    this.noVideo = false;
    this.channelMhz = channel.mhz;
    this.band = channel.band;
    this.persistSettings();
    this.showChannel();
    this.tune(true);
  }

  private followSignal(mhz: number, hdz: boolean): void {
    const near = hdz ? hdzChannelAt(mhz) : channelAt(mhz, this.band);
    if (near) this.band = near.band;
    this.channelMhz = near ? near.mhz : Math.round(mhz);
    this.hdzero = hdz;
    this.persistSettings();
    this.applyView();
    this.showChannel();
  }

  private pickSignal(mhz: number, hdz: boolean): void {
    this.followSignal(mhz, hdz);
    this.tune(true);
  }

  private toggleTestCard(): void {
    this.stopVideo();
    this.testCardOn = !this.testCardOn;
    fpvmonitor.testCard(this.testCardOn);
  }

  private hideControls(): void {
    clearTimeout(this.controlsTimer);
    this.controlsTimer = -1;
    this.controlsVisible = false;
  }

  private showControls(): void {
    clearTimeout(this.controlsTimer);
    this.controlsVisible = true;
    this.controlsTimer = this.controlsHovered ? -1 :
      setTimeout(() => this.hideControls(), CONTROLS_TIMEOUT_MS);
  }

  private toggleControls(): void {
    if (this.controlsVisible) this.hideControls();
    else this.showControls();
  }

  private onControlsHover(isHover: boolean): void {
    if (!this.isDesktop) {
      return;
    }
    this.controlsHovered = isHover;
    if (isHover) {
      this.showControls();
    } else {
      this.hideControls();
    }
  }

  private openMenu(): void {
    this.hideControls();
    this.menuOpen = true;
    fpvmonitor.setBackdrop(true, false);
    this.applyBrightness();
    if (this.tab === 1 && this.status.mode !== 'scan' && this.linkState === LinkState.RUNNING) {
      this.startSweep();
    }
  }

  private closeMenu(): void {
    this.hideControls();
    this.peek = 0;
    this.menuOpen = false;
    this.stopSweep();
    fpvmonitor.setBackdrop(false, false);
    this.applyBrightness();
  }

  private onSurfaceArea(area: Area): void {
    this.surfaceX = Number(area.globalPosition.x);
    this.surfaceY = Number(area.globalPosition.y);
    this.rootW = Number(area.width);
    this.rootH = Number(area.height);
    this.syncPreviewArea();
  }

  private onPreviewArea(area: Area): void {
    this.previewX = Number(area.globalPosition.x);
    this.previewY = Number(area.globalPosition.y);
    this.previewW = Number(area.width);
    this.previewH = Number(area.height);
    this.previewMeasured = true;
    this.syncPreviewArea();
  }

  private syncPreviewArea(): void {
    if (!this.menuOpen || !this.previewMeasured) {
      return;
    }
    // Native preview coordinates are relative to the XComponent surface.
    const x: number = this.previewX - this.surfaceX;
    const y: number = this.previewY - this.surfaceY;
    const w: number = this.previewW;
    const h: number = this.previewH;
    const ui = this.getUIContext();
    const left: number = Math.round(ui.vp2px(x));
    const top: number = Math.round(ui.vp2px(y));
    const right: number = Math.round(ui.vp2px(x + w));
    const bottom: number = Math.round(ui.vp2px(y + h));
    fpvmonitor.log('preview: area ' + left.toString() + ',' + top.toString() + ',' +
      right.toString() + ',' + bottom.toString() + ' surface ' + this.surfaceX.toString() + ',' +
      this.surfaceY.toString());
    fpvmonitor.setPreview(left, top, right, bottom, ui.vp2px(PREVIEW_RADIUS));
  }

  private drawSpectrum(): void {
    if (!this.canvasReady) {
      return;
    }
    const message = this.linkState !== LinkState.RUNNING ? $r('app.string.fpv_spectrum_no_radio') :
      (this.sweepOn || this.status.mode === 'scan') ? $r('app.string.fpv_spectrum_sweeping') :
        $r('app.string.fpv_spectrum_hint');
    drawSpectrum(this.canvasContext, this.spectrum, this.spectrumSystem, this.band, this.djiModel,
      this.channelMhz, this.text(message));
  }

  private statusColor(): string {
    if (this.linkState === LinkState.RUNNING) {
      if (this.overloaded) return WARN;
      return this.status.video !== null && this.status.video.locked ? LIVE : WARN;
    }
    if (this.linkState === LinkState.WAITING || this.linkState === LinkState.DENIED) {
      return WARN;
    }
    if (this.linkState === LinkState.FAILED) {
      return ERROR;
    }
    return TEXT_2;
  }

  private linkStateText(): ResourceStr {
    if (this.linkState === LinkState.RUNNING) {
      if (this.status.mode === 'test') return $r('app.string.fpv_status_usb_test');
      if (this.status.mode === 'scan') return $r('app.string.fpv_scan_running');
      if (this.sweepOn) return $r('app.string.fpv_status_sweeping');
      if (this.hdzero && this.channelMhz > 0 && !this.status.usb3) {
        return this.usb2Resource($r('app.string.hdzero_usb2_set'), $r('app.string.fpv_hdzero_needs_usb3'));
      }
      return this.status.video?.locked ? '' : $r('app.string.no_signal');
    }
    if (this.linkState === LinkState.OPENING) return $r('app.string.fpv_status_opening');
    if (this.linkState === LinkState.REOPENING) return $r('app.string.fpv_status_reopening');
    if (this.linkState === LinkState.SWITCHING) {
      return $r('app.string.fpv_status_switching');
    }
    if (this.linkState === LinkState.PERMISSION) {
      return $r('app.string.fpv_status_permission');
    }
    if (this.linkState === LinkState.DENIED) {
      return $r('app.string.fpv_status_denied');
    }
    if (this.linkState === LinkState.WAITING) {
      return $r('app.string.fpv_status_waiting');
    }
    if (this.linkState === LinkState.FAILED) {
      return $r('app.string.fpv_status_failed');
    }
    return $r('app.string.fpv_status_no_adapter');
  }

  private statusLineText(): ResourceStr {
    if (this.linkState === LinkState.NO_ADAPTER) return $r('app.string.fpv_status_no_adapter_detail');
    if (this.linkState === LinkState.PERMISSION) return $r('app.string.fpv_status_permission_detail');
    if (this.linkState === LinkState.DENIED) return $r('app.string.fpv_status_denied_detail');
    if (this.linkState === LinkState.SWITCHING) return $r('app.string.fpv_status_switching_detail');
    if (this.linkState !== LinkState.RUNNING) return this.linkMessage || this.linkStateText();
    if (this.sweepOn) return $r('app.string.fpv_status_sweeping_detail');
    if (this.status.mode === 'scan') return $r('app.string.fpv_scan_progress', this.status.scanStep, this.status.scanSteps);
    if (this.status.mode === 'test') {
      const test = this.status.test;
      if (test !== null) {
        return this.text($r('app.string.usb_test_status'), zeroDecimal(test.rateMsps), zeroDecimal(test.seconds),
          test.banks, test.expected, test.seqGaps, test.restarts);
      }
      return $r('app.string.fpv_status_starting');
    }
    if (this.hdzero && this.channelMhz > 0 && !this.status.usb3 && this.status.mode === 'idle') {
      return this.usb2Resource($r('app.string.hdzero_usb2_set'), $r('app.string.fpv_hdzero_needs_usb3'));
    }
    if (this.status.undecodedMode !== null) {
      return this.text($r('app.string.undecoded_mode_advice'), this.status.undecodedMode);
    }
    const video = this.status.video;
    if (!video?.locked) {
      if (this.status.mode === 'watch') return this.noVideo ? $r('app.string.fpv_status_still_looking') : $r('app.string.fpv_status_looking');
      return this.noVideo ? $r('app.string.fpv_status_ready_nothing_found') : $r('app.string.fpv_status_ready_detail');
    }
    if (this.overloaded) {
      const advice = this.overloadAdvice();
      if (!this.status.hdzero && this.status.usb3 && !this.weakSignalFillsIt()) {
        return advice + ' ' + this.text($r('app.string.fpv_overload_rate_advice'));
      }
      return advice;
    }
    const blackWhite = video.colour ? '' :
      ' · ' + this.text(this.status.usb3 ? $r('app.string.fpv_status_black_and_white') :
        $r('app.string.fpv_status_black_and_white_usb2'));
    const snr = this.status.snrDb === null ? '' : ' · ' + zeroDecimal(this.status.snrDb) + ' dB';
    return video.std + blackWhite + ' · ' + zeroDecimal(video.fps) + ' fps' + snr;
  }

  private text(resource: Resource, ...args: Array<string | number>): string {
    try {
      return this.context?.resourceManager.getStringSync(resource.id, ...args) ?? '';
    } catch (error) {
      fpvmonitor.log('Resource text unavailable: ' + String(error));
      return '';
    }
  }

  private usb2Resource(set: Resource, found: Resource): Resource {
    return this.settings?.usbMode === UsbMode.USB2 ? set : found;
  }

  private receiverState(state: string): string {
    switch (state) {
      case 'closed': return this.text($r('app.string.rx_closed'));
      case 'opening': return this.text($r('app.string.rx_opening'));
      case 'starting': return this.text($r('app.string.rx_starting'));
      case 'streaming': return this.text($r('app.string.rx_streaming'));
      case 'lost': return this.text($r('app.string.rx_lost'));
      case 'error': return this.text($r('app.string.rx_error'));
      default: return state || '—';
    }
  }

  private statsText(): string {
    const st = this.status;
    const gain = st.gainAuto ? this.text($r('app.string.fpv_choice_auto')) : oneDecimal(st.gainDb) + ' dB';
    const rate = st.fallback ? $r('app.string.rx_fallback') : $r('app.string.rx_rate');
    const lines: string[] = [
      'USB ' + (st.usb3 ? '3' : '2') + ' · ' + (st.chip || this.text($r('app.string.rx_adapter'))),
      this.text($r('app.string.rx_status'), this.receiverState(st.rxState), st.banks),
      this.text(rate, oneDecimal(st.watchMsps)),
      this.text($r('app.string.rx_gain'), gain),
      this.text($r('app.string.rx_load'), zeroDecimal(st.load * 100) + '%',
        st.queueDropped, st.streamDropped, st.decodeDropped),
      this.text($r('app.string.stats_restarts'), st.restarts)
    ];
    if (st.antennas !== null) {
      const antennas = st.antennas;
      let use: string = antennas.diversity.toLowerCase() === 'combine' ?
        (st.hdzero ? this.text($r('app.string.stats_combined')) :
          this.text($r('app.string.stats_together'), zeroDecimal(antennas.snrC))) :
        this.text(antennas.active === 1 ? $r('app.string.stats_using_b') : $r('app.string.stats_using_a'));
      lines.push(this.text($r('app.string.stats_antennas'), zeroDecimal(antennas.snrA),
        zeroDecimal(antennas.snrB)) + ' · ' + use);
    }
    if (!st.usb3) {
      lines.unshift(this.text(this.usb2Resource($r('app.string.usb2_set_advice'), $r('app.string.fpv_usb2_advice'))));
    }
    if (st.undecodedMode !== null) {
      lines.unshift(this.text($r('app.string.undecoded_mode_advice'), st.undecodedMode));
    }
    if (st.rxError) lines.push(this.text($r('app.string.error_detail'), st.rxError));
    else if (st.lastFault) lines.push(this.text($r('app.string.fault_detail'), st.lastFault));
    if (this.linkCause) lines.push(this.text($r('app.string.link_detail'), this.linkCause));
    return lines.join('\n');
  }

  private weakSignalFillsIt(): boolean {
    return !this.status.hdzero && this.keepingUp.demodFilled && this.weakSignal;
  }

  private overloadAdvice(): string {
    if (this.weakSignalFillsIt()) {
      return this.text($r('app.string.fpv_overload_advice_weak_signal'));
    }
    if (this.diversityMode === 1) {
      return this.text(this.status.hdzero ? $r('app.string.fpv_hdzero_overload_advice') :
        $r('app.string.fpv_overload_advice'));
    }
    return this.text(this.status.hdzero ? $r('app.string.fpv_hdzero_overload_advice_on_best') :
      $r('app.string.fpv_overload_advice_on_best'));
  }

  private latencyText(): string {
    const l = this.latency;
    let base = '';
    let slow = 0;
    if (l.shownTop > 0) {
      base = this.text($r('app.string.latency_shown'), oneDecimal(l.shownTop), oneDecimal(l.shownBottom));
      slow = l.shownSlow;
    } else if (l.expectedTop > 0) {
      base = this.text($r('app.string.latency_expected'), oneDecimal(l.expectedTop), oneDecimal(l.expectedBottom));
      slow = l.expectedSlow;
    } else if (l.queuedTop > 0) {
      base = this.text($r('app.string.latency_queued'), oneDecimal(l.queuedTop), oneDecimal(l.queuedBottom));
      slow = l.queuedSlow;
    } else {
      return this.text($r('app.string.latency_pending'));
    }
    if (slow > 0) {
      base += ' · ' + this.text($r('app.string.latency_slow'), oneDecimal(slow));
    }
    if (l.refreshHz > 0) {
      base += ' · ' + this.text($r('app.string.latency_display'), zeroDecimal(l.refreshHz));
    }
    return base;
  }

  private standard(): string {
    if (this.feed % 2 === 0) return '';
    if (this.testCardOn) return 'NTSC';
    return this.status.video?.locked ? this.status.video.std : '';
  }

  private refreshLanguage(): void {
    this.clips = this.dvr?.summary() ?? '';
    this.syncQuality();
    this.drawSpectrum();
  }

  private syncQuality(): void {
    this.qualityText = this.dvr?.label(this.quality, this.bitrate, this.hdzero,
      this.hdzero ? this.hdzWide : this.wide, this.standard()) ?? this.text(QUALITY[this.quality]);
  }

  private keepLabel(gb: number): string {
    return gb === 0 ? this.text($r('app.string.fpv_dvr_keep_all')) :
      this.text($r('app.string.fpv_dvr_keep_gb'), gb);
  }

  private syncClips(): void {
    if (!this.dvr) return;
    const result = this.dvr.keepAndCount(this.dvrKeepGb);
    this.clips = result.clips;
    if (result.deleted > 0) {
      this.toast(this.text($r('app.string.dvr_deleted_oldest'), result.deleted,
        this.dvr.sizeWords(result.deletedBytes), this.keepLabel(this.dvrKeepGb)));
    }
  }

  private chooseKeep(gb: number): void {
    if (!this.dvr) return;
    const bytes = this.dvr.totalBytes();
    if (gb === 0 || bytes <= gb * 1000000000) {
      this.saveKeep(gb);
      return;
    }
    this.getUIContext().showAlertDialog({
      title: $r('app.string.fpv_dvr_keep_confirm_title'),
      message: this.text($r('app.string.fpv_dvr_keep_confirm'), this.dvr.sizeWords(bytes), this.keepLabel(gb)),
      buttons: [
        { value: $r('app.string.fpv_cancel'), action: () => {} },
        { value: $r('app.string.fpv_dvr_keep_delete'), action: () => { this.saveKeep(gb); } }
      ]
    });
  }

  private saveKeep(gb: number): void {
    this.dvrKeepGb = gb;
    this.persistSettings();
    this.syncClips();
  }

  private saveKeepValue(): void {
    const gb = Number(this.keepValue.trim());
    if (!Number.isInteger(gb) || gb < 1 || gb > 10000) {
      this.toast(this.text($r('app.string.fpv_dvr_keep_not_a_number'), 10000));
      return;
    }
    this.editingKeep = false;
    this.chooseKeep(gb);
  }

  private toast(message: ResourceStr, ...args: Array<string | number>): void {
    try {
      const text: string = typeof message === 'string' ? message : this.text(message, ...args);
      this.getUIContext().getPromptAction().showToast({ message: text });
    } catch (error) {
      fpvmonitor.log('Toast unavailable: ' + String(error));
    }
  }

  private updateVideo(): void {
    const video = this.status.video;
    const previousFeed = this.feed;
    this.feed = fpvmonitor.pictureGeneration();
    const standard = this.standard();
    const now = Date.now();
    const live = this.feed % 2 !== 0;
    const watching = this.status.mode === 'watch' || this.testCardOn;
    if (video?.locked && this.noVideo) this.noVideo = false;
    if (video?.locked && this.hdzero && video.wide !== null && video.wide !== this.hdzWide) {
      this.hdzWide = video.wide;
      this.onViewChanged();
    }
    if (this.recordingVideo && this.dvr?.ended()) {
      this.stopVideo();
    }
    if (this.recordingVideo) {
      const uptime = systemDateTime.getUptime(systemDateTime.TimeType.STARTUP);
      this.recordingSeconds = Math.floor((uptime - this.recordingStartedAt) / 1000);
    }
    if (standard !== this.lastStandard || previousFeed !== this.feed) {
      this.lastStandard = standard;
      this.standardSince = now;
      this.syncQuality();
    }
    if (!this.autoRecord) {
      if (!this.recordingVideo) this.recordedStandard = '';
      return;
    }
    if (this.recordedStandard.length === 0) {
      if (!this.recordingVideo && standard.length > 0 && now - this.standardSince >= 1000) {
        this.startVideo();
      }
      return;
    }
    if (!watching || (standard.length > 0 && standard !== this.recordedStandard) ||
      (!live && now - this.standardSince >= 10000)) {
      this.recordedStandard = '';
      if (this.recordingVideo) this.stopVideo();
    }
  }

  private startVideo(): void {
    const standard = this.standard();
    if (!this.dvr || this.recordingVideo || this.saving || !standard) return;
    if (this.feed !== fpvmonitor.pictureGeneration()) return;
    this.recordedStandard = standard;
    if (!this.dvr.available()) {
      this.toast($r('app.string.fpv_dvr_no_encoder'));
      return;
    }
    this.recordingVideo = this.dvr.start(standard, this.hdzero ? this.hdzWide : this.wide,
      this.quality, this.bitrate, this.dvrOsd, this.dvrMic);
    if (this.recordingVideo) {
      this.recordingStartedAt = systemDateTime.getUptime(systemDateTime.TimeType.STARTUP);
      this.recordingSeconds = 0;
    } else {
      this.toast(this.dvr.recordingFailure(true));
    }
  }

  private async stopVideo(): Promise<void> {
    if (!this.recordingVideo || this.saving || !this.dvr) return;
    this.saving = true;
    this.recordingVideo = false;
    try {
      const result = await this.dvr.stop();
      this.syncClips();
      if (result && this.pollTimer >= 0) this.toast(result);
    } catch (error) {
      fpvmonitor.log('DVR: ' + String(error));
      this.toast($r('app.string.fpv_dvr_cannot_publish'));
    } finally {
      this.saving = false;
    }
  }

  private selectQuality(index: number): void {
    this.choosingQuality = false;
    if (index === 3) {
      this.customValue = (this.bitrate / 1000000).toString();
      this.editingRate = true;
      return;
    }
    this.quality = index;
    this.syncQuality();
    this.persistSettings();
  }

  @Builder
  QualityPicker() {
    Stack() {
      Column().width('100%').height('100%').backgroundColor('#88000000')
        .onClick(() => { this.choosingQuality = false; })
      Scroll() {
        Column() {
          Text($r('app.string.fpv_dvr_bitrate_title')).fontColor(TEXT).fontSize(20).fontWeight(FontWeight.Medium)
            .margin({ bottom: 12 })
          ForEach(QUALITY, (name: Resource, i: number) => {
            Row({ space: 16 }) {
              Stack() {
                Row().width(18).height(18).borderRadius(9)
                  .border({ color: this.quality === i ? LIVE : DETAIL, width: 2 })
                if (this.quality === i) {
                  Row().width(10).height(10).borderRadius(5).backgroundColor(LIVE)
                }
              }
              Text(i === 3 ? $r('app.string.fpv_dvr_quality_custom_choice') : this.dvr?.label(i, this.bitrate, this.hdzero,
                this.hdzero ? this.hdzWide : this.wide, this.standard()) ?? name).fontColor(TEXT).fontSize(15).layoutWeight(1)
            }.constraintSize({ minHeight: 44 }).width('100%').focusable(true).onClick(() => this.selectQuality(i))
          })
          Text($r('app.string.fpv_cancel')).fontColor(LIVE).fontSize(15).alignSelf(ItemAlign.End).padding(8).focusable(true)
            .onClick(() => { this.choosingQuality = false; })
        }.alignItems(HorizontalAlign.Start).width('100%').padding(22)
      }.width('94%').constraintSize({ maxWidth: 390, maxHeight: '94%' })
        .backgroundColor(PANEL).borderRadius(22).clip(true)
    }.width('100%').height('100%')
  }

  @Builder
  KeepPicker() {
    Stack() {
      Column().width('100%').height('100%').backgroundColor('#88000000')
        .onClick(() => { this.choosingKeep = false; })
      Scroll() {
        Column() {
          Text($r('app.string.fpv_dvr_keep_title')).fontColor(TEXT).fontSize(20).fontWeight(FontWeight.Medium)
            .margin({ bottom: 12 })
          ForEach(KEEP_CHOICES, (gb: number, i: number) => {
            Row({ space: 16 }) {
              Stack() {
                Row().width(18).height(18).borderRadius(9)
                  .border({ color: this.dvrKeepGb === gb ? LIVE : DETAIL, width: 2 })
                if (this.dvrKeepGb === gb) {
                  Row().width(10).height(10).borderRadius(5).backgroundColor(LIVE)
                }
              }
              Text(this.keepLabel(gb)).fontColor(TEXT).fontSize(15).layoutWeight(1)
            }.constraintSize({ minHeight: 44 }).width('100%').focusable(true).onClick(() => {
              this.choosingKeep = false;
              this.chooseKeep(gb);
            })
          })
          Row({ space: 16 }) {
            Stack() {
              Row().width(18).height(18).borderRadius(9)
                .border({ color: !KEEP_CHOICES.includes(this.dvrKeepGb) ? LIVE : DETAIL, width: 2 })
              if (!KEEP_CHOICES.includes(this.dvrKeepGb)) {
                Row().width(10).height(10).borderRadius(5).backgroundColor(LIVE)
              }
            }
            Text($r('app.string.fpv_dvr_keep_custom_choice')).fontColor(TEXT).fontSize(15).layoutWeight(1)
          }.constraintSize({ minHeight: 44 }).width('100%').focusable(true).onClick(() => {
            this.choosingKeep = false;
            this.keepValue = this.dvrKeepGb > 0 ? this.dvrKeepGb.toString() : '';
            this.editingKeep = true;
          })
          Text($r('app.string.fpv_cancel')).fontColor(LIVE).fontSize(15).alignSelf(ItemAlign.End).padding(8).focusable(true)
            .onClick(() => { this.choosingKeep = false; })
        }.alignItems(HorizontalAlign.Start).width('100%').padding(22)
      }.width('94%').constraintSize({ maxWidth: 390, maxHeight: '94%' })
        .backgroundColor(PANEL).borderRadius(22).clip(true)
    }.width('100%').height('100%')
  }

  private saveRate(): void {
    const bits = Math.round(Number(this.customValue) * 1000000);
    if (!Number.isFinite(bits) || bits <= 0 || bits > 2147483647) {
      this.toast($r('app.string.fpv_dvr_bitrate_not_a_number'));
      return;
    }
    if (!this.dvr?.supportsCustom(bits, this.hdzero, this.hdzero ? this.hdzWide : this.wide, this.standard())) {
      this.toast($r('app.string.fpv_dvr_bitrate_unsupported'));
      return;
    }
    this.bitrate = bits;
    this.quality = 3;
    this.syncQuality();
    this.persistSettings();
    this.editingRate = false;
  }

  private changeBand(code: string): void {
    const before = spanFor(this.spectrumSystem, this.band);
    this.band = code;
    this.persistSettings();
    if (this.tab !== 1) return;
    if (before[0] !== spanFor(this.spectrumSystem, this.band)[0]) {
      this.spectrum = emptySpectrum();
      if (this.sweepOn) this.startSweep();
    }
    this.drawSpectrum();
  }

  private pickSpectrum(x: number): void {
    const span = spanFor(this.spectrumSystem, this.band);
    const mhz = span[0] + x / this.canvasContext.width * (span[1] - span[0]);
    const list = markers(this.spectrumSystem, this.band, this.djiModel, this.spectrum);
    const point = list.sort((a: Channel, b: Channel) => Math.abs(a.mhz - mhz) - Math.abs(b.mhz - mhz))[0];
    const carrier = this.spectrum.carriers.find((c: SpectrumCarrier) => Math.abs(c.mhz - mhz) < 8);
    if (carrier) this.pickCarrier(carrier);
    else if (point && Math.abs(point.mhz - mhz) < 9 && this.spectrumSystem !== 1) this.pickSignal(point.mhz, this.spectrumSystem === 2);
    else if (this.spectrumSystem === 0) this.pickSignal(mhz, false);
    else this.toast($r('app.string.fpv_spectrum_analog_only'));
    this.drawSpectrum();
  }

  private pickCarrier(c: SpectrumCarrier): void {
    const kind = c.kind.toLowerCase();
    const hdz = kind.includes('hdz') || (!kind && this.spectrumSystem === 2);
    if (hdz) {
      const channel = hdzChannelAt(c.mhz, HDZ_SNAP_MHZ);
      if (channel) {
        this.pickSignal(channel.mhz, true);
        return;
      }
    }
    if (kind || (this.spectrumSystem === 1 && djiMarker(this.djiModel, c.mhz, c.width))) {
      this.toast($r('app.string.fpv_spectrum_analog_only'));
      return;
    }
    this.pickSignal(c.mhz, false);
  }

  private carrierLabel(c: SpectrumCarrier): string {
    let name = '';
    if (c.kind.toLowerCase() === 'wifi') return 'Wi-Fi ' + Math.round((c.mhz - 5000) / 5);
    if (this.spectrumSystem === 1) name = djiMarker(this.djiModel, c.mhz, c.width);
    if (this.spectrumSystem === 2 || c.kind.toLowerCase().includes('hdz')) {
      name = hdzChannelAt(c.mhz, HDZ_SNAP_MHZ)?.name ?? '';
    }
    return (c.kind ? c.kind + ' ' : '') + (name || channelLabel(c.mhz, this.band));
  }

  private strength(channel: Channel): number {
    let best = -1;
    for (const p of this.status.pilots) {
      if (Math.abs(p.mhz - channel.mhz) < SAME_CHANNEL_MHZ) best = Math.max(best, p.snr, 0);
    }
    return best;
  }

  private spectrumCarriers(): SpectrumCarrier[] {
    if (this.spectrum.signals.length === 0) return this.spectrum.carriers;
    return this.spectrum.carriers.filter((carrier: SpectrumCarrier) => carrier.kind.toLowerCase() !== 'wifi');
  }

  private spectrumWifi(): SpectrumSignal[] {
    return wifiSignals(this.spectrum, spanFor(this.spectrumSystem, this.band));
  }

  private spectrumNote(): ResourceStr | null {
    if (this.linkState !== LinkState.RUNNING) return null;
    const carriers = this.spectrumCarriers();
    const wifi = this.spectrumWifi();
    let activeWifi = false;
    for (const signal of wifi) {
      if (signal.active) activeWifi = true;
    }
    if (carriers.length > 0 || activeWifi) return $r('app.string.fpv_spectrum_in_use');
    if (wifi.length > 0) return $r('app.string.spectrum_idle_wifi');
    if (this.status.mode === 'scan') return $r('app.string.spectrum_waiting_scan');
    if (this.sweepOn && this.spectrum.sweeps === 0) {
      const span: number[] = spanFor(this.spectrumSystem, this.band);
      return $r('app.string.spectrum_span', span[0], span[1]);
    }
    if (!this.spectrum.empty) return $r('app.string.spectrum_no_signals');
    return null;
  }

  private railWidth(): number {
    // Reserve enough height for three rows and the taller of the two video formats.
    const pictureSpace = this.cardHeight - RAIL_PADDING * 3 - TAB_GAP * 2 - 3 * 40;
    const width = this.menuWidth * (this.spacious ? 0.38 : 0.31);
    return Math.max(180, Math.min(width, pictureSpace * 4 / 3 + RAIL_PADDING * 2));
  }

  private previewWidth(): number {
    if (this.menuWidth < 660) {
      return Math.min(this.menuWidth * 0.25, 78 * this.videoAspect());
    }
    return this.railWidth() - RAIL_PADDING * 2;
  }

  private tabHeight(): number {
    const pictureHeight = this.previewWidth() / this.videoAspect();
    const available = this.cardHeight - pictureHeight - RAIL_PADDING * 3 - TAB_GAP * 2;
    return Math.max(36, Math.floor(available / 3));
  }

  private columns(): number {
    return this.panelWidth < 400 ? 2 : 4;
  }

  private channelRows(): number[] {
    const rows: number[] = [];
    for (let i = 0; i < this.currentChannels().length; i += this.columns()) rows.push(i);
    return rows;
  }

  private tileHeight(): number {
    const rows = this.channelRows().length;
    const chrome = this.spacious ? 246 : 162;
    const gap = this.spacious ? 14 : 8;
    return Math.min(this.spacious ? 216 : 110,
      Math.max(rows > 2 ? 46 : 56, (this.cardHeight - chrome - (rows - 1) * gap) / rows));
  }

  private tunesBeside(): boolean {
    if (this.linkState === LinkState.RUNNING) return this.status.tunesBeside;
    return this.offsetTune && this.sampleRate !== 2;
  }

  private channelWay(channel: Channel): InTheWay | null {
    const heard = this.sweepMemory.over(this.currentChannels(), Date.now());
    return inTheWay(channel.mhz, this.hdzero, this.tunesBeside(), heard ?? []);
  }

  private channelRating(channel: Channel): Rating {
    return ratingOf(this.channelWay(channel));
  }

  private isBestChannel(channel: Channel): boolean {
    return this.channelRating(channel) === Rating.BEST;
  }

  private isTakenChannel(channel: Channel): boolean {
    return this.channelRating(channel) === Rating.TAKEN;
  }

  private channelMark(channel: Channel): string {
    const value: Rating = this.channelRating(channel);
    if (value === Rating.BEST) return '★';
    if (value === Rating.TAKEN) return '●';
    return '';
  }

  private channelAccessibility(channel: Channel): string {
    const value: Rating = this.channelRating(channel);
    const mark: string = value === Rating.BEST ? this.text($r('app.string.channel_best')) :
      value === Rating.TAKEN ? this.text($r('app.string.channel_taken')) : '';
    return channel.name + ', ' + channel.mhz + ' MHz' + (mark.length > 0 ? ', ' + mark : '');
  }

  private hasTakenChannel(): boolean {
    const list = this.currentChannels();
    for (let i = 0; i < list.length; i++) {
      if (this.channelRating(list[i]) === Rating.TAKEN) return true;
    }
    return false;
  }

  private channelWayWords(channel: Channel, way: InTheWay): string {
    if (way.kind === WayKind.ON_AIR && way.signal !== null) {
      return this.text(way.signal.active ? $r('app.string.channel_on_air') :
        $r('app.string.channel_on_air_idle'), channel.name, way.signal.label);
    }
    if (way.kind === WayKind.CLOCK) {
      return this.text(this.hdzero ? $r('app.string.channel_clock_line_hdzero') :
        $r('app.string.channel_clock_line'), channel.name, way.mhz);
    }
    return this.text(this.hdzero ? $r('app.string.channel_blind_spot_hdzero') :
      $r('app.string.channel_blind_spot'), channel.name);
  }

  private channelMarksText(): ResourceStr {
    const heard = this.sweepMemory.over(this.currentChannels(), Date.now());
    const selected = this.currentChannels().find((channel: Channel) => channel.mhz === this.channelMhz);
    if (selected !== undefined) {
      const way = this.channelWay(selected);
      if (way !== null) return this.channelWayWords(selected, way);
    }
    return heard === null ? $r('app.string.channel_sweep_hint') : '';
  }

  private bandName(name: string): ResourceStr {
    if (name === 'Raceband') return $r('app.string.race_band');
    if (name === 'Lowband') return $r('app.string.low_band');
    return name;
  }

  @Builder
  BandPicker() {
    if ((this.tab === 0 && !this.hdzero) || (this.tab === 1 && this.spectrumSystem === 0)) {
      Segments({ choices: BAND_LABELS, selected: bandIndex(this.band), span: 228, tall: 34,
        pick: (i: number) => this.changeBand(BAND_LABELS[i]) })
    } else if (this.tab === 0 || this.spectrumSystem === 2) {
      Segments({ choices: HDZ_TITLES.map((name: string) => this.bandName(name)), selected: this.band === 'L' ? 1 : 0, span: 196, tall: 34,
        pick: (i: number) => this.changeBand(i === 1 ? 'L' : 'R') })
    } else {
      Segments({ choices: DJI, selected: this.djiModel, span: 186, tall: 34, pick: (i: number) => {
        this.djiModel = i;
        this.persistSettings();
        this.drawSpectrum();
      } })
    }
  }

  @Builder
  ChannelTile(channel: Channel) {
    Row() {
      Column({ space: 1 }) {
        Row({ space: 5 }) {
          Text(channel.name).fontWeight(FontWeight.Medium).fontSize(this.spacious ? 30 : 19)
            .fontColor(this.channelMhz === channel.mhz ? INK : TEXT)
          if (this.isBestChannel(channel)) {
            Text('★').fontSize(this.spacious ? 18 : 12.5).fontColor(LIVE)
          } else if (this.isTakenChannel(channel)) {
            Text('●').fontSize(this.spacious ? 14 : 9).fontColor(WARN)
          }
        }.alignItems(VerticalAlign.Center)
        Text(channel.mhz.toString()).fontSize(this.spacious ? 17 : 11.5)
          .fontColor(this.channelMhz === channel.mhz ? '#99000000' : DETAIL)
      }.alignItems(HorizontalAlign.Start)
      Blank()
      if (this.strength(channel) >= 0) {
        Bars({ snr: this.strength(channel), light: this.channelMhz === channel.mhz })
      }
    }
    .padding({ left: this.spacious ? 22 : 12, right: this.spacious ? 22 : 10 }).layoutWeight(1).height(this.tileHeight())
    .backgroundColor(this.channelMhz === channel.mhz ? '#EDEDED' : FILL)
    .border({ radius: 14, color: this.channelMhz === channel.mhz ? '#EDEDED' : EDGE, width: 1 })
    .focusable(true).accessibilityGroup(true).accessibilitySelected(this.channelMhz === channel.mhz)
    .accessibilityText(this.channelAccessibility(channel))
    .onClick(() => this.chooseChannel(channel))
  }

  @Builder
  ChannelPage() {
    Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.SpaceBetween, alignItems: ItemAlign.Center,
      space: { cross: LengthMetrics.vp(8) } }) {
      Segments({ choices: [$r('app.string.fpv_system_analog'), $r('app.string.fpv_system_hdzero')], selected: this.hdzero ? 1 : 0, span: 144, tall: 34,
        pick: (i: number) => {
          this.hdzero = i === 1;
          this.onViewChanged();
          this.showChannel();
          this.tune(true);
        } })
      Row({ space: 12 }) {
        if (!this.hdzero && this.panelWidth >= 550) {
          Text(this.bandName(bandTitle(this.band))).fontSize(this.spacious ? 15 : 12.5).fontColor(DETAIL).maxLines(1)
        }
        this.BandPicker()
      }
    }.width('100%').margin({ bottom: this.spacious ? 22 : 12 })
    Column({ space: this.spacious ? 14 : 8 }) {
      ForEach(this.channelRows(), (row: number) => {
        Row({ space: this.spacious ? 14 : 8 }) {
          ForEach(this.currentChannels().slice(row, row + this.columns()), (ch: Channel) => {
            this.ChannelTile(ch)
          }, (ch: Channel) => ch.name)
        }.width('100%')
      }, (row: number) => this.columns().toString() + '-' + row.toString())
    }.width('100%')
    Row({ space: this.spacious ? 18 : 12 }) {
      Row({ space: 5 }) {
        Text('★').fontColor(LIVE).fontSize(this.spacious ? 16 : 12)
        Text(this.text(this.sweepMemory.over(this.currentChannels(), Date.now()) === null ?
          $r('app.string.channel_best_adapter') : $r('app.string.channel_best')))
          .fontColor(DETAIL).fontSize(this.spacious ? 15 : 12)
      }.alignItems(VerticalAlign.Center)
      if (this.hasTakenChannel()) {
        Row({ space: 5 }) {
          Text('●').fontColor(WARN).fontSize(this.spacious ? 13 : 9)
          Text($r('app.string.channel_taken')).fontColor(DETAIL).fontSize(this.spacious ? 15 : 12)
        }.alignItems(VerticalAlign.Center)
      }
      Text(this.channelMarksText()).fontColor(DETAIL).fontSize(this.spacious ? 15 : 12)
        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).layoutWeight(1)
    }.width('100%').alignItems(VerticalAlign.Center)
      .margin({ top: this.spacious ? 18 : 10, bottom: this.spacious ? 4 : 2 })
    Row({ space: 14 }) {
      Pill({ label: this.status.mode === 'scan' ? $r('app.string.fpv_scan_running') : $r('app.string.fpv_scan'),
        available: this.linkState === LinkState.RUNNING && this.status.mode !== 'scan',
        action: () => this.startScan() })
      if (this.linkState === LinkState.RUNNING) {
        if (this.status.mode === 'scan' || !this.status.pilots.length) {
          Text(this.status.mode === 'scan' ? $r('app.string.fpv_scan_progress', this.status.scanStep, this.status.scanSteps) :
            this.noVideo ? $r('app.string.fpv_scan_found_nothing') : $r('app.string.fpv_scan_hint'))
            .fontColor(DETAIL).fontSize(this.spacious ? 15 : 12.5)
        }
        Scroll() {
          Row({ space: 8 }) {
            ForEach(this.status.pilots, (p: PilotInfo) => {
              Row({ space: 8 }) {
                Text((p.hdz ? 'HDZ ' : '') + channelLabel(p.mhz, p.hdz ? 'R' : this.band))
                  .fontSize(this.spacious ? 16 : 13.5).fontColor(TEXT)
                Bars({ snr: Math.max(0, p.snr) })
              }.padding({ left: 14, right: 14 }).height(this.spacious ? 46 : 36).backgroundColor(FILL).borderRadius(18)
                .focusable(true).onClick(() => this.pickSignal(p.mhz, p.hdz))
            })
          }
        }.scrollable(ScrollDirection.Horizontal).scrollBar(BarState.Off).layoutWeight(1).align(Alignment.Start)
      }
    }.width('100%').margin({ top: this.spacious ? 24 : 14 })
  }

  @Builder
  SpectrumPage() {
    Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.SpaceBetween, alignItems: ItemAlign.Center,
      space: { cross: LengthMetrics.vp(8) } }) {
      Segments({ choices: SYSTEMS, selected: this.spectrumSystem, span: 216, tall: 34,
        pick: (i: number) => {
          const before = spanFor(this.spectrumSystem, this.band);
          this.spectrumSystem = i;
          this.persistSettings();
          if (before[0] !== spanFor(i, this.band)[0]) {
            this.spectrum = emptySpectrum();
            if (this.sweepOn) this.startSweep();
          }
          this.drawSpectrum();
        } })
      this.BandPicker()
    }.width('100%')
    Canvas(this.canvasContext)
      .width('100%').height(Math.max(128, this.cardHeight - (this.spacious ? 186 : this.panelWidth < 490 ? 174 : 132)))
      .margin({ top: 10, bottom: 12 }).borderRadius(14).clip(true)
      .onReady(() => {
        this.canvasReady = true;
        this.drawSpectrum();
      })
      .onAreaChange(() => this.drawSpectrum())
      .onDisAppear(() => { this.canvasReady = false; })
      .onClick((event: ClickEvent) => this.pickSpectrum(event.x))
    Row({ space: 12 }) {
      Pill({ label: this.sweepOn ? $r('app.string.fpv_sweep_running') : $r('app.string.fpv_sweep'),
        available: this.linkState === LinkState.RUNNING && !this.sweepOn && this.status.mode !== 'scan',
        action: () => this.startSweep() })
      if (this.spectrumNote() !== null) {
        Text(this.spectrumNote() ?? '').fontColor(DETAIL).fontSize(this.spacious ? 15 : 12.5)
      }
      if (this.spectrumCarriers().length > 0 || this.spectrumWifi().length > 0) {
        Scroll() {
          Row({ space: 8 }) {
            ForEach(this.spectrumCarriers(), (c: SpectrumCarrier) => {
              Pill({ label: this.carrierLabel(c), tall: 36,
                action: () => this.pickCarrier(c) })
            })
            ForEach(this.spectrumWifi(), (signal: SpectrumSignal) => {
              Pill({
                label: signal.label + ' · ' +
                  this.text(signal.active ? $r('app.string.wifi_in_use') : $r('app.string.wifi_idle')),
                tall: 36,
                action: () => {
                  this.toast($r('app.string.fpv_spectrum_analog_only'));
                }
              })
            })
          }
        }.scrollable(ScrollDirection.Horizontal).scrollBar(BarState.Off).layoutWeight(1)
      }
    }.width('100%')
  }
  private setPeek(title: number): void {
    if (this.peek === title) return;
    this.peek = title;
    fpvmonitor.setBackdrop(!title, false);
    this.applyBrightness();
  }

  private adjustSlider(title: Resource, value: number, mode: SliderChangeMode): void {
    if (mode === SliderChangeMode.Begin || mode === SliderChangeMode.Moving) this.setPeek(title.id);
    if (title.id === $r('app.string.fpv_brightness_value').id) this.pictureBrightness = value;
    else if (title.id === $r('app.string.fpv_eye_spacing').id) this.eyeSpacing = value;
    else if (title.id === $r('app.string.fpv_horizontal_offset').id) this.eyeOffsetX = value;
    else if (title.id === $r('app.string.fpv_vertical_offset').id) this.eyeOffsetY = value;
    else if (this.goggles) this.gogglesScale = value;
    else this.pictureScale = value;
    if (mode === SliderChangeMode.End || mode === SliderChangeMode.Click) {
      this.setPeek(0);
      this.persistSettings();
    }
    this.applyView();
    this.applyBrightness();
  }

  private sliderDefault(title: Resource): number {
    if (title.id === $r('app.string.fpv_brightness_value').id) return Defaults.brightness;
    if (title.id === $r('app.string.fpv_eye_spacing').id) return Defaults.eyeSpacing;
    if (title.id === $r('app.string.fpv_horizontal_offset').id) return Defaults.eyeOffsetX;
    if (title.id === $r('app.string.fpv_vertical_offset').id) return Defaults.eyeOffsetY;
    return this.goggles ? Defaults.gogglesScale : Defaults.scale;
  }

  private resetSlider(title: Resource): void {
    const value = this.sliderDefault(title);
    if (title.id === $r('app.string.fpv_brightness_value').id) this.pictureBrightness = value;
    else if (title.id === $r('app.string.fpv_eye_spacing').id) this.eyeSpacing = value;
    else if (title.id === $r('app.string.fpv_horizontal_offset').id) this.eyeOffsetX = value;
    else if (title.id === $r('app.string.fpv_vertical_offset').id) this.eyeOffsetY = value;
    else if (this.goggles) this.gogglesScale = value;
    else this.pictureScale = value;
    this.setPeek(0);
    this.onViewChanged();
  }

  private sliderValue(title: Resource): number {
    if (title.id === $r('app.string.fpv_brightness_value').id) return this.pictureBrightness;
    if (title.id === $r('app.string.fpv_eye_spacing').id) return this.eyeSpacing;
    if (title.id === $r('app.string.fpv_horizontal_offset').id) return this.eyeOffsetX;
    if (title.id === $r('app.string.fpv_vertical_offset').id) return this.eyeOffsetY;
    return this.goggles ? this.gogglesScale : this.pictureScale;
  }

  private sliderDetail(title: Resource, detail: ResourceStr): ResourceStr {
    if (title.id === $r('app.string.fpv_brightness_value').id) return zeroDecimal(this.pictureBrightness * 100) + '%';
    if (title.id === $r('app.string.fpv_size').id) {
      const percent = zeroDecimal(this.sliderValue(title) * 100) + '%';
      return this.goggles ? $r('app.string.half_size', percent) : $r('app.string.full_size', percent);
    }
    return detail;
  }

  @Builder
  AdjustSlider(title: Resource, min: number, max: number) {
    Row({ space: 8 }) {
      Slider({ value: this.sliderValue(title), min: min, max: max, step: 0.01 })
        .layoutWeight(1).height(38).trackColor(EDGE).selectedColor(LIVE).blockColor(Color.White)
        .blockSize({ width: 18, height: 18 }).trackThickness(5)
        .onChange((value: number, mode: SliderChangeMode) => this.adjustSlider(title, value, mode))
        .onTouch((e: TouchEvent) => {
          if (e.type === TouchType.Cancel) this.setPeek(0);
        })
      Button({ type: ButtonType.Circle }) {
        SymbolGlyph($r('sys.symbol.arrow_counterclockwise'))
          .fontSize(this.spacious ? 22 : 19).fontColor([DETAIL])
      }
        .width(this.spacious ? 40 : 36).height(this.spacious ? 40 : 36).padding(0)
        .backgroundColor(FILL).border({ width: 1, color: EDGE })
        .accessibilityText($r('app.string.reset_default'))
        .onClick(() => this.resetSlider(title))
    }.width(this.spacious ? 328 : 260).constraintSize({ maxWidth: '100%' })
  }

  @Builder
  AdjustRow(title: Resource, detail: ResourceStr, min: number, max: number) {
    Column() {
      Setting({ title: title, detail: this.sliderDetail(title, detail) }) {
        this.AdjustSlider(title, min, max)
      }
    }.opacity(!this.peek || this.peek === title.id ? 1 : 0)
      .backgroundColor(this.peek === title.id ? '#B00A0C0F' : Color.Transparent).borderRadius(18)
  }

  @Builder
  ViewPage() {
    Column() {
      Setting({ title: $r('app.string.fpv_aspect_ratio'), detail: $r('app.string.fpv_aspect_ratio_detail'), first: true }) {
        Segments({ choices: ['4:3', '16:9'], selected: this.wide ? 1 : 0, span: 150, pick: (i: number) => {
          this.wide = i === 1;
          this.onViewChanged();
        } })
      }
    }.opacity(this.peek ? 0 : 1)
    Column() {
      Setting({ title: $r('app.string.fpv_scaling'), detail: FIT_DETAIL[this.fit] }) {
        Segments({ choices: [$r('app.string.fpv_scaling_fit'), $r('app.string.fpv_scaling_stretch'), $r('app.string.fpv_scaling_crop')], selected: this.fit, span: 216, pick: (i: number) => {
          this.fit = i;
          this.onViewChanged();
        } })
      }
    }.opacity(this.peek ? 0 : 1)
    if (!this.goggles) {
      this.AdjustRow($r('app.string.fpv_size'), '', SCALE_MIN, 1.5)
    }
    Column() {
      Setting({ title: $r('app.string.fpv_info_detail'), detail: $r('app.string.fpv_info_detail_detail') }) {
        Segments({ choices: [$r('app.string.fpv_info_detail_none'), $r('app.string.fpv_info_detail_minimal'), $r('app.string.fpv_info_detail_full')], selected: this.infoDetail, span: 216, pick: (i: number) => {
          this.infoDetail = i;
          this.persistSettings();
        } })
      }
    }.opacity(this.peek ? 0 : 1)
    Column() {
      Setting({ title: $r('app.string.fpv_screen_brightness'), detail: $r('app.string.fpv_screen_brightness_detail') }) {
        Segments({ choices: [$r('app.string.fpv_choice_auto'), $r('app.string.fpv_screen_brightness_set')], selected: this.brightnessSet ? 1 : 0, span: 170, pick: (i: number) => {
          this.brightnessSet = i === 1;
          this.onViewChanged();
        } })
      }
    }.opacity(this.peek ? 0 : 1)
    if (this.brightnessSet) {
      this.AdjustRow($r('app.string.fpv_brightness_value'), '', 0, 1)
    }
    SwitchRow({ title: $r('app.string.fpv_goggles'), detail: $r('app.string.fpv_goggles_detail'),
      checked: this.goggles, change: (v: boolean) => {
        this.goggles = v;
        this.onViewChanged();
        if (v) setTimeout((): void => { this.scroller.scrollEdge(Edge.Bottom); }, 60);
      } }).opacity(this.peek ? 0 : 1)
    if (this.goggles) {
      this.AdjustRow($r('app.string.fpv_size'), '', SCALE_MIN, 1.5)
      this.AdjustRow($r('app.string.fpv_eye_spacing'), $r('app.string.fpv_eye_spacing_detail'), -1, 1)
      this.AdjustRow($r('app.string.fpv_horizontal_offset'), $r('app.string.fpv_horizontal_offset_detail'), -1, 1)
      this.AdjustRow($r('app.string.fpv_vertical_offset'), $r('app.string.fpv_vertical_offset_detail'), -1, 1)
    }
  }

  @Builder
  PicturePage() {
    SwitchRow({ title: $r('app.string.fpv_max_screen_hz'), first: true,
      detail: this.text($r('app.string.fpv_max_screen_hz_detail')) +
      (this.hz ? '\n' + this.text($r('app.string.refresh_now'), this.hz) : ''), checked: this.maxScreenHz, change: (v: boolean) => {
        this.maxScreenHz = v;
        this.matchRefresh();
        this.onPictureChanged();
      } })
    SwitchRow({ title: $r('app.string.fpv_vsync'), detail: $r('app.string.fpv_vsync_detail'),
      checked: this.vsync, change: (v: boolean) => {
        this.vsync = v;
        this.onPictureChanged();
      } })
    SectionHeader({ title: $r('app.string.fpv_system_analog'), open: this.analogSectionOpen, toggle: () => {
      this.analogSectionOpen = !this.analogSectionOpen;
    } })
    if (this.analogSectionOpen) {
      SwitchRow({ title: $r('app.string.fpv_comb_filter'), detail: $r('app.string.fpv_comb_filter_detail'),
        checked: this.comb, change: (v: boolean) => {
          this.comb = v;
          this.onPictureChanged();
        } })
      SwitchRow({ title: $r('app.string.fpv_smooth_lines'), detail: $r('app.string.fpv_smooth_lines_detail'),
        checked: this.smoothLines, change: (v: boolean) => {
          this.smoothLines = v;
          this.onPictureChanged();
        } })
      Setting({ title: $r('app.string.fpv_hold_torn'),
        detail: this.text($r('app.string.fpv_hold_torn_detail')) }) {
        Segments({
          choices: [$r('app.string.hold_torn_off'), $r('app.string.hold_torn_1'), $r('app.string.hold_torn_2')],
          selected: this.holdFrames,
          span: 184,
          pick: (i: number) => {
            this.holdFrames = i;
            this.onPictureChanged();
          }
        })
      }
      SwitchRow({ title: $r('app.string.fpv_auto_levels'), detail: $r('app.string.fpv_auto_levels_detail'),
        checked: this.autoLevels, change: (v: boolean) => {
          this.autoLevels = v;
          this.onPictureChanged();
        } })
      SwitchRow({ title: $r('app.string.fpv_noise_filter'), detail: $r('app.string.fpv_noise_filter_detail'),
        checked: this.noiseFilter, change: (v: boolean) => {
          this.noiseFilter = v;
          this.onPictureChanged();
        } })
      SwitchRow({ title: $r('app.string.fpv_weak_signal'), detail: $r('app.string.fpv_weak_signal_detail'),
        checked: this.weakSignal, change: (v: boolean) => {
          this.weakSignal = v;
          this.onPictureChanged();
        } })
    }
    SectionHeader({ title: $r('app.string.fpv_system_hdzero'), open: this.hdzSectionOpen, toggle: () => {
      this.hdzSectionOpen = !this.hdzSectionOpen;
    } })
    if (this.hdzSectionOpen) {
      SwitchRow({ title: $r('app.string.fpv_hdzero_osd'), detail: $r('app.string.fpv_hdzero_osd_detail'),
        checked: this.osd, change: (v: boolean) => {
          this.osd = v;
          this.onPictureChanged();
        } })
      SwitchRow({ title: $r('app.string.fpv_hdzero_hide'), detail: $r('app.string.fpv_hdzero_hide_detail'),
        checked: this.hdzHide, change: (v: boolean) => {
          this.hdzHide = v;
          this.onPictureChanged();
        } })
    }
  }

  private checkCapture(): void {
    const prefix = this.capturePrefix;
    const zip = this.captureZip;
    if (!prefix || zip === null || this.packing) return;
    if (prefix === this.recording.busy || prefix === this.recording.waiting) return;
    this.capturePrefix = '';
    this.captureZip = null;
    if (prefix !== this.recording.last) {
      zip.drop();
      this.captureSeriesActive = false;
      this.captureSeriesNth = 0;
      return;
    }
    if (this.recording.lastEnd === 'failed') {
      zip.drop();
      this.captureSeriesActive = false;
      this.captureSeriesNth = 0;
      this.captureLastSaved = '';
      this.markCaptureOver(2);
      this.toast($r('app.string.fpv_dev_capture_not_written'));
      return;
    }
    this.packing = true;
    const logPath = this.context ? this.context.filesDir + '/fpvmonitor.log' : '';
    const header = this.logHeader();
    Promise.resolve().then(() => zip.finish(logPath, header)).then((result: CaptureResult) => {
      let message = this.text(result.partial ? $r('app.string.partial_capture') :
        $r('app.string.fpv_dvr_saved'), result.name);
      if (result.leftOutPercent > 0) {
        message += '. ' + this.text($r('app.string.fpv_dev_capture_left_out'), result.leftOutPercent);
      }
      this.captureLastSaved = message;
      this.markCaptureOver(1);
      if (this.pollTimer >= 0) {
        this.toast(message);
      }
      if (this.captureSeriesActive) {
        this.captureNextAt = Date.now() + 2000;
      } else {
        this.captureSeriesNth = 0;
      }
    }).catch((error: Error) => {
      zip.drop();
      fpvmonitor.log('IQ: ' + String(error));
      if (this.pollTimer >= 0) this.toast($r('app.string.zip_failed'));
      this.captureSeriesActive = false;
      this.captureSeriesNth = 0;
      this.captureLastSaved = '';
      this.markCaptureOver(2);
    }).finally(() => { this.packing = false; });
  }

  private checkCaptureSeries(): void {
    if (!this.captureSeriesActive || this.captureNextAt <= 0) return;
    if (this.capturePrefix || this.packing || this.recording.busy || this.recording.waiting || this.testing()) return;
    if (Date.now() < this.captureNextAt) return;
    this.captureNextAt = 0;
    this.captureSeriesNth++;
    this.capture();
  }

  private captureDirectories(): string[] {
    const directories: string[] = [];
    const shared = this.dvr?.downloadDirectory() ?? '';
    if (shared) directories.push(shared);
    if (this.filesDir && this.filesDir !== shared) directories.push(this.filesDir);
    return directories;
  }

  private captureDirectory(): string {
    return this.dvr?.downloadDirectory() || this.filesDir;
  }

  private iqFolder(): string {
    return this.dvr?.downloadDirectory() ? 'Download/fpvMONITOR' : this.text($r('app.string.private_iq'));
  }

  private captureMsps(): number {
    if (this.usb2 || this.link?.usb2) return 5;
    return this.sampleRate === 2 ? 20 : 40;
  }

  private captureBusy(): boolean {
    return this.packing || this.capturePrefix.length > 0 || this.captureZip !== null ||
      this.recording.busy.length > 0 || this.recording.waiting.length > 0;
  }

  private startCapture(): void {
    if (this.captureBusy() || this.testing()) return;
    this.captureSeriesNth = this.repeatCapture ? 1 : 0;
    this.captureSeriesActive = this.repeatCapture;
    this.captureNextAt = 0;
    this.captureLastSaved = '';
    this.captureOver = 0;
    this.capture();
  }

  private stopCapture(): void {
    this.captureSeriesActive = false;
    if (this.recording.waiting) {
      fpvmonitor.record(0, '');
    }
  }

  private capture(): void {
    if (this.capturePrefix || this.captureBusy() || this.testing()) return;
    const seconds = [2, 5, 10][this.iqLength];
    const msps = this.captureMsps();
    const bytes = seconds * msps * 8000000;
    const directory = this.captureDirectory();
    if (freeSpace(directory) < bytes + 200000000) {
      this.toast($r('app.string.no_space'));
      this.captureSeriesActive = false;
      this.captureSeriesNth = 0;
      return;
    }
    const stamp = captureStamp(new Date());
    let name = stamp;
    let suffix = 1;
    while (fileExists(directory + '/' + name + '.pk48') || fileExists(directory + '/' + name + '.zip') ||
      fileExists(directory + '/' + name + '.zip.part') ||
      fileExists(directory + '/' + name + '.json') || fileExists(directory + '/' + name + '.seq') ||
      this.captureNames.has(name)) {
      name = stamp + '-' + suffix;
      suffix++;
    }
    this.captureNames.add(name);
    const zip = new CaptureZip(directory, name);
    let fd = -1;
    try {
      fd = zip.begin();
    } catch (error) {
      fpvmonitor.log('IQ: ' + String(error));
      zip.drop();
      this.toast($r('app.string.zip_failed'));
      this.captureSeriesActive = false;
      this.captureSeriesNth = 0;
      return;
    }
    this.captureZip = zip;
    this.capturePrefix = directory + '/' + name;
    this.captureLastSaved = '';
    try {
      fpvmonitor.record(seconds, this.capturePrefix, fd);
    } catch (error) {
      fpvmonitor.log('IQ: ' + String(error));
      this.captureZip = null;
      this.capturePrefix = '';
      zip.drop();
      this.toast($r('app.string.zip_failed'));
      this.captureSeriesActive = false;
      this.captureSeriesNth = 0;
    }
  }

  private captureButtonLabel(): ResourceStr {
    if (this.recording.waiting) return $r('app.string.fpv_cancel');
    if (this.captureSeriesActive) return $r('app.string.fpv_dev_capture_stop');
    if (this.packing) return $r('app.string.fpv_record_saving');
    if (this.recording.busy) return $r('app.string.fpv_dev_capture_running');
    return $r('app.string.fpv_dev_capture_button');
  }

  private fullscreenCaptureLabel(): ResourceStr {
    if (this.captureOver === 1) return $r('app.string.info_iq_saved');
    if (this.captureOver === 2) return $r('app.string.info_iq_failed');
    return this.captureButtonLabel();
  }

  private markCaptureOver(state: number): void {
    this.captureOver = state;
    this.captureOverUntil = Date.now() + 5000;
  }

  private captureButtonAvailable(): boolean {
    if (this.testing()) return false;
    if (this.recording.waiting) return true;
    if (this.captureSeriesActive) return true;
    return !this.packing && this.recording.busy.length === 0;
  }

  private captureAction(): void {
    if (this.recording.waiting || this.captureSeriesActive) {
      this.stopCapture();
    } else {
      this.startCapture();
    }
  }

  private captureDetail(): ResourceStr {
    let detail: ResourceStr = $r('app.string.fpv_dev_capture_detail');
    if (this.recording.busy) {
      detail = this.recording.writingOut ?
        $r('app.string.fpv_dev_capture_writing', Math.round(this.recording.written * 100)) :
        this.text($r('app.string.capture_progress_text'), oneDecimal(this.recording.doneS),
          zeroDecimal(this.recording.totalS));
    } else if (this.recording.waiting) {
      detail = $r('app.string.fpv_dev_capture_waiting');
    } else if (this.packing) {
      detail = $r('app.string.fpv_dev_saving');
    } else if (this.captureLastSaved.length > 0) {
      let words = this.captureLastSaved;
      if (this.captureSeriesActive && this.captureNextAt > Date.now()) {
        words += '. ' + this.text($r('app.string.fpv_dev_capture_next'), 2);
      }
      if (this.captureSeriesActive) {
        return this.text($r('app.string.fpv_dev_capture_nth'), this.captureSeriesNth, words);
      }
      return words;
    } else if (this.captureSeriesActive && this.captureNextAt > Date.now()) {
      detail = this.text($r('app.string.fpv_dev_capture_next'), 2);
    }
    if (this.captureSeriesNth > 0 && this.captureSeriesActive) {
      const words: string = typeof detail === 'string' ? detail : this.text(detail);
      return this.text($r('app.string.fpv_dev_capture_nth'), this.captureSeriesNth, words);
    }
    return detail;
  }

  private usbCheckDetail(): ResourceStr {
    const state = this.usbCheckState;
    switch (state.kind) {
      case UsbCheckKind.MEASURING:
        return this.text($r('app.string.fpv_usb_check_progress'), state.msps, state.doneS, 60);
      case UsbCheckKind.WAITING:
        return this.text($r('app.string.fpv_usb_check_waiting'), state.msps);
      case UsbCheckKind.SAVING:
        return $r('app.string.fpv_dev_saving');
      case UsbCheckKind.SAVED:
        return state.words + '\n' + this.text($r('app.string.fpv_dev_logs_saved'), state.name, this.iqFolder());
      case UsbCheckKind.FAILED:
        return state.why;
      default:
        return $r('app.string.fpv_usb_check_detail');
    }
  }

  private usbCheckButtonLabel(): ResourceStr {
    if (this.usbCheckState.kind === UsbCheckKind.MEASURING || this.usbCheckState.kind === UsbCheckKind.WAITING) {
      return $r('app.string.fpv_dev_capture_stop');
    }
    if (this.usbCheckState.kind === UsbCheckKind.SAVING) return $r('app.string.fpv_dev_saving');
    return $r('app.string.fpv_usb_check_start');
  }

  private usbCheckAvailable(): boolean {
    if (this.usbCheckState.kind === UsbCheckKind.MEASURING || this.usbCheckState.kind === UsbCheckKind.WAITING) {
      return true;
    }
    if (this.usbCheckState.kind === UsbCheckKind.SAVING) return false;
    return !this.captureBusy() && !this.captureSeriesActive;
  }

  private toggleUsbCheck(): void {
    if (this.usbCheck === null) return;
    if (this.usbCheck.isRunning()) {
      this.usbCheck.stop();
    } else if (!this.captureBusy() && !this.captureSeriesActive) {
      this.usbCheck.start();
    }
  }

  private saveLog(): void {
    if (!this.context) return;
    try {
      const name = 'fpvmonitor-log-' + timestampName(new Date()) + '.txt';
      writeLogFile(this.captureDirectory() + '/' + name, this.context.filesDir + '/fpvmonitor.log', this.logHeader());
      this.toast($r('app.string.fpv_dvr_saved'), name);
    } catch (err) {
      this.toast($r('app.string.log_failed'));
    }
  }

  private logHeader(): string {
    let bundle = 'com.licardo.fpvmonitor';
    try {
      bundle = bundleManager.getBundleInfoForSelfSync(bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT).name;
    } catch (error) {
    }
    const settings = this.settings === null ? '' : this.settings.summary();
    return 'fpvMONITOR ' + BuildInfo.VERSION + ' ' + BuildInfo.COMMIT + ' (' + bundle + '), ' +
      deviceInfo.manufacture + ' ' + deviceInfo.productModel + ', HarmonyOS ' + deviceInfo.osFullName +
      ' (API ' + deviceInfo.sdkApiVersion + ')\nhardware: ' + deviceInfo.hardwareModel + ', software ' +
      deviceInfo.softwareModel + ', ABI ' + deviceInfo.abiList + ', build ' + deviceInfo.buildType +
      '\nsaved ' + new Date().toISOString() +
      '\nsettings: ' + settings + '\n\n==== fpvmonitor.log ====\n';
  }

  private showFiles(video: boolean): void {
    if (!this.context) return;
    if (video) {
      this.dvr?.openRecordings();
      return;
    }
    const writing = ['.pk48', '.json', '.seq'].map((ext: string) => (this.recording.busy || this.capturePrefix) + ext);
    const folders = this.captureDirectories();
    const folder = this.iqFolder();
    const showList = (): void => {
      if (this.context) openFiles(this.context, folders, false, writing, folder);
    };
    const dvr = this.dvr;
    if (!dvr || !dvr.downloadDirectory()) {
      showList();
      return;
    }
    const local = listFiles([this.filesDir], false, writing).length > 0;
    if (local) {
      openFiles(this.context, folders, false, writing, folder, () => dvr.openDownloadFolder(showList));
    } else {
      dvr.openDownloadFolder(showList);
    }
  }

  @Builder
  SignalPage() {
    Setting({ title: $r('app.string.fpv_sample_rate'), first: true,
      detail: $r('app.string.fpv_sample_rate_detail') }) {
      Segments({ choices: [$r('app.string.fpv_choice_auto'), $r('app.string.fpv_sample_rate_40'), $r('app.string.fpv_sample_rate_20')], selected: this.sampleRate, span: 216, pick: (i: number) => {
        this.sampleRate = i;
        this.onSignalChanged();
      } })
    }
    Setting({ title: $r('app.string.usb_mode'), detail: $r('app.string.usb_mode_detail') }) {
      Segments({
        choices: [$r('app.string.fpv_choice_auto'), $r('app.string.usb_mode_3'), $r('app.string.usb_mode_2')],
        selected: this.usbMode,
        span: 184,
        pick: (i: number) => {
          this.usbMode = i;
          this.persistSettings();
          this.link?.usbModeChanged();
        }
      })
    }
    Setting({ title: $r('app.string.fpv_diversity'),
      detail: $r('app.string.fpv_diversity_detail') }) {
      Segments({ choices: [$r('app.string.fpv_diversity_best'), $r('app.string.fpv_diversity_combine')], selected: this.diversityMode === 1 ? 1 : 0, span: 184, pick: (i: number) => {
        this.diversityMode = i === 1 ? 1 : 2;
        this.onSignalChanged();
      } })
    }
    SwitchRow({ title: $r('app.string.fpv_offset_tune'), available: this.sampleRate !== 2,
      detail: $r('app.string.fpv_offset_tune_detail'),
      checked: this.offsetTune, change: (v: boolean) => {
        this.offsetTune = v;
        this.onSignalChanged();
      } })
    SwitchRow({ title: $r('app.string.fpv_blind_spot_repair'),
      detail: $r('app.string.fpv_blind_spot_repair_detail'),
      checked: this.blindSpotRepair, change: (v: boolean) => {
        this.blindSpotRepair = v;
        this.onSignalChanged();
      } })
    Setting({ title: $r('app.string.fpv_gain'), detail: $r('app.string.fpv_gain_detail') }) {
      Segments({ choices: [$r('app.string.fpv_choice_auto'), $r('app.string.fpv_gain_manual')], selected: this.gainAuto ? 0 : 1, span: 170, pick: (i: number) => {
        this.gainAuto = i === 0;
        this.onSignalChanged();
        if (i === 1) setTimeout((): void => { this.scroller.scrollEdge(Edge.Bottom); }, 60);
      } })
    }
    if (!this.gainAuto) {
      Setting({ title: $r('app.string.fpv_manual_gain'), detail: zeroDecimal(this.gainDb) + ' dB' }) {
        Slider({ value: this.gainDb, min: 0, max: 45, step: 1 }).width(this.spacious ? 280 : 216).constraintSize({ maxWidth: '100%' }).selectedColor(LIVE).trackColor(EDGE)
          .onChange((value: number, mode: SliderChangeMode) => {
            this.gainDb = value;
            if (mode === SliderChangeMode.End || mode === SliderChangeMode.Click) this.onSignalChanged();
          })
      }
    }
    if (this.linkState === LinkState.RUNNING) {
      Text(this.statsText() + '\n' + this.latencyText()).fontColor(DETAIL).fontSize(this.spacious ? 15 : 12.5).margin({ top: 14 })
    }
    Row() {
      Pill({ label: this.developer ? $r('app.string.fpv_dev_options_hide') : $r('app.string.fpv_dev_options'), action: () => {
        this.developer = !this.developer;
        if (this.developer) setTimeout((): void => { this.scroller.scrollEdge(Edge.Bottom); }, 60);
      } })
      Text($r('app.string.fpv_app_version', BuildInfo.VERSION, BuildInfo.COMMIT))
        .fontSize(this.spacious ? 15 : 12).fontColor(DETAIL).maxLines(1).margin({ left: 12 })
        .textAlign(TextAlign.End).layoutWeight(1)
    }.width('100%').justifyContent(FlexAlign.SpaceBetween).alignItems(VerticalAlign.Center)
      .padding({ top: 16, bottom: 8 })
    if (this.developer) {
      Setting({ title: $r('app.string.fpv_usb_check'), detail: this.usbCheckDetail() }) {
        Pill({ label: this.usbCheckButtonLabel(), available: this.usbCheckAvailable(),
          action: () => this.toggleUsbCheck() })
      }
      Setting({ title: $r('app.string.fpv_dev_capture_length'), detail: $r('app.string.capture_rate', this.captureMsps()) }) {
        Segments({ choices: ['2 s', '5 s', '10 s'], selected: this.iqLength, span: 184,
          pick: (i: number) => { this.iqLength = i; } })
      }
      SwitchRow({ title: $r('app.string.fpv_dev_capture_again'),
        detail: this.text($r('app.string.fpv_dev_capture_again_detail'), 2),
        checked: this.repeatCapture, available: !this.captureSeriesActive,
        change: (v: boolean) => { this.repeatCapture = v; } })
      Setting({ title: $r('app.string.fpv_dev_capture'), detail: this.captureDetail() }) {
        Pill({ label: this.captureButtonLabel(), available: this.captureButtonAvailable(),
          action: () => this.captureAction() })
      }
      SwitchRow({ title: $r('app.string.dev_capture_over_picture'),
        detail: $r('app.string.dev_capture_over_picture_detail'),
        checked: this.captureButton,
        change: (v: boolean) => {
          this.captureButton = v;
          this.persistSettings();
        } })
      Setting({ title: $r('app.string.fpv_dev_logs'), detail: $r('app.string.log_detail') }) {
        Pill({ label: $r('app.string.fpv_save'), action: () => this.saveLog() })
      }
      Setting({ title: $r('app.string.fpv_dev_files'), detail: $r('app.string.private_iq') }) {
        Pill({ label: $r('app.string.fpv_dev_open'), action: () => this.showFiles(false) })
      }
    }
  }

  @Builder
  DvrPage() {
    SwitchRow({ title: $r('app.string.fpv_dvr_auto_record'), detail: $r('app.string.fpv_dvr_auto_record_detail'), first: true,
      checked: this.autoRecord, change: (v: boolean) => {
        this.autoRecord = v;
        this.persistSettings();
      } })
    SwitchRow({ title: $r('app.string.fpv_dvr_record_osd'), detail: $r('app.string.fpv_dvr_record_osd_detail'),
      checked: this.dvrOsd, change: (v: boolean) => {
        this.dvrOsd = v;
        this.persistSettings();
      } })
    SwitchRow({ title: $r('app.string.fpv_dvr_mic'), detail: $r('app.string.fpv_dvr_mic_detail'),
      checked: this.dvrMic, change: (v: boolean) => {
        this.setDvrMic(v);
      } })
    Setting({ title: $r('app.string.fpv_dvr_quality'), detail: $r('app.string.fpv_dvr_quality_detail') }) {
      Pill({ label: this.qualityText, action: () => { this.choosingQuality = true; } })
    }
    Setting({ title: $r('app.string.fpv_dvr_keep'), detail: $r('app.string.fpv_dvr_keep_detail') }) {
      Pill({ label: this.keepLabel(this.dvrKeepGb), action: () => { this.choosingKeep = true; } })
    }
    Setting({ title: $r('app.string.fpv_dvr_recordings'), detail: this.clips }) {
      Pill({ label: $r('app.string.fpv_dvr_open'), action: () => this.showFiles(true) })
    }
  }
  @Builder
  StatusLine() {
    Row({ space: 12 }) {
      Text(this.statusLineText()).fontSize(this.spacious ? 15 : 12.5).fontColor(DETAIL)
        .maxLines(this.menuWidth < 660 ? 2 : 1)
        .textOverflow({ overflow: TextOverflow.Ellipsis }).layoutWeight(1)
      if (this.linkState === LinkState.DENIED || this.linkState === LinkState.FAILED ||
        this.linkState === LinkState.WAITING) {
        Text(this.linkState === LinkState.DENIED ? $r('app.string.fpv_status_denied_action') : this.linkState === LinkState.WAITING ?
          $r('app.string.fpv_status_waiting_action') : $r('app.string.fpv_status_try_again')).fontSize(this.spacious ? 16 : 13.5).fontColor(TEXT).fontWeight(FontWeight.Medium)
          .focusable(true).onClick(() => this.link?.retryNow())
      }
    }.width('100%')
      .constraintSize({ minHeight: this.spacious ? 36 : 24 }).padding({ bottom: 6, left: this.menuWidth < 660 ? 8 : 22, right: 12 }).alignItems(VerticalAlign.Top)
  }

  @Builder
  ScreenCorner(angle: number, inward: boolean) {
    Column().width(inward ? 7 : 5).aspectRatio(1)
      .border({ width: { left: inward ? 2 : 1.6, top: inward ? 2 : 1.6 }, color: TEXT })
      .rotate({ angle: inward ? angle + 180 : angle })
  }

  @Builder
  ScreenIcon(inward: boolean) {
    Column({ space: inward ? 4 : 2 }) {
      Row({ space: inward ? 4 : 2 }) {
        this.ScreenCorner(0, inward)
        this.ScreenCorner(90, inward)
      }
      Row({ space: inward ? 4 : 2 }) {
        this.ScreenCorner(270, inward)
        this.ScreenCorner(180, inward)
      }
    }
  }

  @Builder
  RecordIcon(fullscreen: boolean) {
    Stack() {
      if (this.recordingVideo) {
        Row().width(fullscreen ? 18 : 12).height(fullscreen ? 18 : 12)
          .borderRadius(fullscreen ? 4 : 3).backgroundColor('#FF4040')
      } else {
        Row().width(fullscreen ? 18 : 12).height(fullscreen ? 18 : 12)
          .borderRadius(fullscreen ? 9 : 6).backgroundColor('#FF4040')
      }
    }.width(fullscreen ? 44 : 30).aspectRatio(1).borderRadius(fullscreen ? 22 : 15)
      .backgroundColor('#90000000')
  }

  @Builder
  RecordingTime(fullscreen: boolean) {
    Row({ space: fullscreen ? 7 : 4 }) {
      Row().width(fullscreen ? 10 : 8).aspectRatio(1).borderRadius(5).backgroundColor('#FF4040')
      Text(recordingTime(this.recordingSeconds)).fontColor(Color.White).fontSize(fullscreen ? 16 : 12)
        .fontWeight(FontWeight.Medium).fontFeature('"tnum" 1').maxLines(1)
    }
    .accessibilityGroup(true)
    .accessibilityText($r('app.string.recording_active', recordingTime(this.recordingSeconds)))
  }

  @Builder
  VideoControls(fullscreen: boolean) {
    Column().width('100%').height('100%').onClick(() => this.toggleControls())
    if (this.controlsVisible) {
      Button({ type: ButtonType.Circle }) {
        Stack() {
          this.ScreenIcon(fullscreen)
        }.width(fullscreen ? 44 : 30).aspectRatio(1).borderRadius(22).backgroundColor('#90000000')
      }.width(44).height(44).padding(0).backgroundColor(Color.Transparent)
        .position({ right: fullscreen ? 8 : 1, bottom: fullscreen ? 8 : 1 })
        .accessibilityText(fullscreen ? $r('app.string.exit_fullscreen') : $r('app.string.fpv_close_menu'))
        .onClick(() => {
          if (fullscreen) this.openMenu();
          else this.closeMenu();
        })
        .transition(TransitionEffect.OPACITY.animation({ duration: INFO_FADE_MS, curve: Curve.EaseOut }))
    }
    if (!fullscreen && this.controlsVisible && (this.recordingVideo || this.saving || this.standard())) {
      Column({ space: 4 }) {
        Button({ type: ButtonType.Circle }) {
          this.RecordIcon(false)
        }.width(44).height(44).padding(0).backgroundColor(Color.Transparent)
          .enabled(!this.saving)
          .opacity(this.saving ? 0.45 : 1)
          .accessibilityText(this.recordingVideo ? $r('app.string.fpv_record_stop') :
            this.saving ? $r('app.string.fpv_record_saving') : $r('app.string.fpv_record'))
          .onClick(() => {
            this.showControls();
            if (this.recordingVideo) {
              this.recordedStandard = this.lastStandard;
              this.stopVideo();
            } else {
              this.startVideo();
            }
          })
        if (this.recordingVideo) {
          Text(recordingTime(this.recordingSeconds))
            .fontColor(Color.White).fontSize(11).fontWeight(FontWeight.Medium)
            .fontFeature('"tnum" 1').maxLines(1)
            .padding({ left: 6, right: 6 }).height(20).borderRadius(10).backgroundColor('#A6000000')
            .hitTestBehavior(HitTestMode.None)
            .accessibilityText($r('app.string.recording_active', recordingTime(this.recordingSeconds)))
        }
      }.position({ right: 1, top: 1 }).alignItems(HorizontalAlign.End)
        .transition(TransitionEffect.OPACITY.animation({ duration: INFO_FADE_MS, curve: Curve.EaseOut }))
    } else if (!fullscreen && this.recordingVideo) {
      Stack() {
        this.RecordingTime(fullscreen)
      }.height(fullscreen ? 32 : 23).padding({ left: fullscreen ? 12 : 7, right: fullscreen ? 12 : 7 })
        .borderRadius(16).backgroundColor('#A6000000').position({ right: 8, top: 8 + this.titleButtonHeight })
        .hitTestBehavior(HitTestMode.None)
    }
  }

  @Builder
  Preview() {
    Stack({ alignContent: Alignment.TopStart }) {
      // The video lives on a separate full-screen XComponent. Cut a matching
      // aperture out of the panel so its corners cover the black surface too.
      Stack() {
        Column().width('100%').height('100%').borderRadius(PREVIEW_RADIUS)
          .backgroundColor(Color.White).blendMode(BlendMode.DST_OUT)
      }.width('100%').height('100%').backgroundColor(this.menuWidth < 660 ? Color.Black : PANEL)
        .blendMode(BlendMode.SRC_OVER, BlendApplyType.OFFSCREEN)
      Row({ space: 7 }) {
        Row().width(8).height(8).borderRadius(4).backgroundColor(this.statusColor())
        Text(this.menuWidth < 660 || this.recordingVideo ? '' : this.linkStateText()).fontColor(TEXT).fontWeight(FontWeight.Medium).fontSize(this.spacious ? 16 : 13.5)
          .textShadow({ radius: 3, offsetY: 1, color: '#CA000000' }).maxLines(1)
      }.margin({ top: 10, left: 11 })
      this.VideoControls(false)
      Column().width('100%').height('100%')
        .border({ radius: PREVIEW_RADIUS, width: 1, color: '#30FFFFFF' })
        .hitTestBehavior(HitTestMode.None)
    }
    .width(this.previewWidth()).aspectRatio(this.videoAspect())
    .onAreaChange((_old: Area, area: Area) => this.onPreviewArea(area))
    .onHover((isHover: boolean) => this.onControlsHover(isHover))
  }

  @Builder
  TabRow(start: number, end: number) {
    Row({ space: TAB_GAP }) {
      ForEach(TAB_TITLES.slice(start, end), (title: Resource, offset: number) => {
        Text(title).layoutWeight(1).height(this.menuWidth < 660 ? 38 : this.tabHeight())
          .fontColor(this.tab === start + offset ? TEXT : DETAIL)
          .maxLines(1).minFontSize(10).maxFontSize(this.spacious ? 19 : this.menuWidth < 660 ? 14 : 15)
          .textAlign(TextAlign.Center).fontWeight(this.tab === start + offset ? FontWeight.Medium : FontWeight.Regular)
          .backgroundColor(this.tab === start + offset ? '#494D54' : FILL).borderRadius(13)
          .focusable(true).defaultFocus(start + offset === this.tab)
          .accessibilitySelected(this.tab === start + offset)
          .onClick(() => this.selectTab(start + offset))
      })
    }.width('100%')
  }

  @Builder
  Rail() {
    Column() {
      Scroll() {
        Column({ space: TAB_GAP }) {
          this.TabRow(0, 2)
          this.TabRow(2, 4)
          this.TabRow(4, TAB_TITLES.length)
        }.width('100%')
      }.layoutWeight(1).width('100%').scrollBar(BarState.Off).align(Alignment.TopStart)
        .padding(RAIL_PADDING).backgroundColor(PANEL)
      Row() {
        this.Preview()
      }.width('100%').border({ width: { left: RAIL_PADDING, right: RAIL_PADDING, bottom: RAIL_PADDING }, color: PANEL })
    }.width(this.railWidth()).height('100%').borderRadius(22).clip(true)
      .overlay(this.PanelEdge(), { align: Alignment.Center }).opacity(this.peek ? 0 : 1)
  }

  @Builder
  PanelEdge() {
    Column().width('100%').height('100%').border({ width: 1, radius: 22, color: '#1EFFFFFF' })
      .hitTestBehavior(HitTestMode.None)
  }

  @Builder
  CompactRail() {
    Row({ space: 8 }) {
      this.Preview()
      Column({ space: 2 }) {
        this.TabRow(0, 3)
        this.TabRow(3, TAB_TITLES.length)
      }.layoutWeight(1).padding(6).backgroundColor(PANEL).borderRadius(18)
    }.width('100%').height(90).opacity(this.peek ? 0 : 1)
  }

  @Builder
  MenuContents() {
    Scroll(this.scroller) {
      Column() {
        if (this.tab === 0) {
          this.ChannelPage()
        } else if (this.tab === 1) {
          this.SpectrumPage()
        } else if (this.tab === 2) {
          this.ViewPage()
        } else if (this.tab === 3) {
          this.PicturePage()
        } else if (this.tab === 4) {
          this.SignalPage()
        } else if (this.tab === 5) {
          this.DvrPage()
        } else {
          About({ cutoutInsetLeft: this.cutoutInsetLeft, cutoutInsetRight: this.cutoutInsetRight })
        }
      }.width('100%').alignItems(HorizontalAlign.Start)
        .padding(this.spacious ? 28 : this.panelWidth < 460 ? 12 : 16)
    }
    .layoutWeight(1).width('100%').height('100%').align(Alignment.TopStart).scrollBar(BarState.Auto)
    .edgeEffect(EdgeEffect.None).backgroundColor(this.peek ? Color.Transparent : PANEL)
    .borderRadius(22).clip(true)
    .overlay(this.PanelEdge(), { align: Alignment.Center })
    .onAreaChange((_old: Area, area: Area) => {
      this.panelWidth = Number(area.width);
      this.cardHeight = Number(area.height);
    })
  }

  @Builder
  OpenMenu() {
    Column() {
      Column() {
        this.StatusLine()
      }.opacity(this.peek ? 0 : 1)
      if (this.menuWidth < 660) {
        Column({ space: 8 }) {
          this.CompactRail()
          this.MenuContents()
        }.width('100%').layoutWeight(1)
      } else {
        Row({ space: this.spacious ? 20 : 12 }) {
          this.Rail()
          this.MenuContents()
        }.width('100%').layoutWeight(1)
      }
    }
    .width('100%').height('100%')
    .constraintSize({ maxWidth: this.isLargeScreen ? '100%' : 1600, maxHeight: this.isLargeScreen ? '100%' : 880 })
    .padding({ left: this.spacious ? 32 : 12, right: this.spacious ? 32 : 12,
      top: Math.max(this.spacious ? 24 : 8, this.titleButtonHeight + 8), bottom: this.spacious ? 24 : 8 })
    .transition(TransitionEffect.OPACITY.animation({ duration: ZOOM_DURATION_MS, curve: Curve.Linear }))
    .onAreaChange((_old: Area, area: Area) => {
      this.menuWidth = Number(area.width);
      this.spacious = this.menuWidth >= 980 && Number(area.height) >= 570;
    })
  }

  private infoParts(resource: Resource): FormatParts {
    const raw = this.text(resource);
    const pieces = raw.split('%1$s');
    return {
      name: pieces.length > 0 ? pieces[0] : '',
      unit: pieces.length > 1 ? pieces[1].split('%%').join('%') : ''
    };
  }

  private levelColor(level: Level, fallback: string): string {
    if (level === Level.BAD) return ERROR;
    if (level === Level.LOW) return WARN;
    return fallback;
  }

  private receptionName(): string {
    return this.info?.hdzero ? this.infoParts($r('app.string.fpv_info_corrupt')).name :
      this.infoParts($r('app.string.fpv_info_lock')).name;
  }

  private receptionUnit(): string {
    return this.info?.hdzero ? this.infoParts($r('app.string.fpv_info_corrupt')).unit :
      this.infoParts($r('app.string.fpv_info_lock')).unit;
  }

  private receptionValue(): string {
    const reception = this.info?.reception ?? null;
    if (reception === null) return '';
    return reception.corrupt ? sharePercent(reception.value) : wholeNumber(reception.value);
  }

  private receptionColor(): string {
    const reception = this.info?.reception ?? null;
    if (reception === null) return TEXT;
    return this.levelColor(Levels.reception(reception), TEXT);
  }

  private infoBatteryPct(): number | null {
    return this.info?.phone?.batteryPct ?? null;
  }

  private infoHeatC(): number | null {
    return this.info?.phone?.batteryC ?? null;
  }

  private infoBatteryLevel(): Level {
    const pct = this.infoBatteryPct();
    return pct === null ? Level.OK : Levels.battery(pct);
  }

  private infoHeatLevel(): Level {
    const phone = this.info?.phone ?? null;
    return phone === null ? Level.OK : Levels.heat(phone);
  }

  private pictureBounds(): number[] {
    const w = this.rootW;
    const h = this.rootH;
    if (w <= 0 || h <= 0) return [0, 0, w, h];
    const aspect = this.videoAspect();
    let pw = w;
    let ph = h;
    if (this.fit !== 1) {
      const screenWider = w / h > aspect;
      if ((this.fit === 0) === screenWider) pw = h * aspect;
      else ph = w / aspect;
    }
    const scale = this.goggles ? this.gogglesScale : this.pictureScale;
    pw *= scale;
    ph *= scale;
    return [(w - pw) / 2, (h - ph) / 2, (w + pw) / 2, (h + ph) / 2];
  }

  private infoPlace(): string {
    const box = this.pictureBounds();
    const left = box[0];
    const right = this.rootW - box[2];
    const foot = this.rootH - box[3];
    if (this.videoAspect() > 4 / 3) return 'split';
    if (left >= 60 && right >= 60) return 'split';
    if (foot >= 24) return 'foot';
    if (left >= 60) return 'left';
    if (right >= 60) return 'right';
    return 'foot';
  }

  @Builder
  ChannelFiguresFor() {
    if (this.info?.channel !== null && this.info?.channel !== undefined) {
      InfoFigure({ name: '', value: this.info?.channel ?? '', unit: '', color: TEXT, valueSize: 20 })
    }
    if (this.infoDetail === 2) {
      InfoFigure({
        name: this.infoParts($r('app.string.fpv_info_mhz')).name,
        value: wholeNumber(this.info?.mhz ?? 0),
        unit: this.infoParts($r('app.string.fpv_info_mhz')).unit,
        color: TEXT_2
      })
      if (this.info?.usb2) {
        InfoFigure({ name: '', value: this.text($r('app.string.fpv_info_usb2')), unit: '', color: ERROR })
      } else if (this.info?.offsetMhz !== null && this.info?.offsetMhz !== undefined) {
        InfoFigure({
          name: this.infoParts($r('app.string.fpv_info_mhz')).name,
          value: signedMhz(this.info?.offsetMhz ?? 0),
          unit: this.infoParts($r('app.string.fpv_info_mhz')).unit,
          color: this.levelColor(Levels.offset(this.info?.offsetMhz ?? 0), TEXT_2)
        })
      }
      if (this.info?.format !== null && this.info?.format !== undefined) {
        InfoFigure({ name: '', value: this.info?.format ?? '', unit: '', color: TEXT_2 })
      }
    }
    if (this.infoBatteryPct() !== null) {
      InfoFigure({
        name: this.infoParts($r('app.string.fpv_info_battery')).name,
        value: wholeNumber(this.infoBatteryPct() ?? 0),
        unit: this.infoParts($r('app.string.fpv_info_battery')).unit,
        color: this.levelColor(this.infoBatteryLevel(), TEXT_2),
        battery: this.infoBatteryPct() ?? -1
      })
    }
    if (this.infoDetail === 2 && this.infoHeatC() !== null) {
      InfoFigure({
        name: this.infoParts($r('app.string.fpv_info_heat')).name,
        value: wholeNumber(this.infoHeatC() ?? 0),
        unit: this.infoParts($r('app.string.fpv_info_heat')).unit,
        color: this.levelColor(this.infoHeatLevel(), TEXT_2)
      })
    }
  }

  @Builder
  LinkFiguresFor() {
    if (this.info?.snrA !== null && this.info?.snrA !== undefined) {
      InfoFigure({
        name: this.infoParts($r('app.string.fpv_info_antenna_a')).name,
        value: wholeNumber(this.info?.snrA ?? 0),
        unit: this.infoParts($r('app.string.fpv_info_antenna_a')).unit,
        color: this.info?.using === 1 ? TEXT_2 : TEXT
      })
    }
    if (this.info?.snrB !== null && this.info?.snrB !== undefined) {
      InfoFigure({
        name: this.infoParts($r('app.string.fpv_info_antenna_b')).name,
        value: wholeNumber(this.info?.snrB ?? 0),
        unit: this.infoParts($r('app.string.fpv_info_antenna_b')).unit,
        color: this.info?.using === 0 ? TEXT_2 : TEXT
      })
    }
    if (this.info?.reception !== null && this.info?.reception !== undefined) {
      InfoFigure({
        name: this.receptionName(),
        value: this.receptionValue(),
        unit: this.receptionUnit(),
        color: this.receptionColor()
      })
    }
    if (this.infoDetail === 2) {
      if (this.info?.usb !== null && this.info?.usb !== undefined) {
        InfoFigure({
          name: this.infoParts($r('app.string.fpv_info_usb')).name,
          value: wholeNumber(this.info?.usb ?? 0),
          unit: this.infoParts($r('app.string.fpv_info_usb')).unit,
          color: this.levelColor(Levels.usb(this.info?.usb ?? 0), TEXT)
        })
      }
      if (this.info?.rateMsps !== null && this.info?.rateMsps !== undefined) {
        InfoFigure({
          name: this.infoParts($r('app.string.fpv_info_rate')).name,
          value: wholeNumber(this.info?.rateMsps ?? 0),
          unit: this.infoParts($r('app.string.fpv_info_rate')).unit,
          color: this.info?.fellBack ? WARN : TEXT
        })
      }
      if (this.info?.load !== null && this.info?.load !== undefined) {
        InfoFigure({
          name: this.infoParts($r('app.string.fpv_info_load')).name,
          value: wholeNumber(this.info?.load ?? 0),
          unit: this.infoParts($r('app.string.fpv_info_load')).unit,
          color: this.levelColor(Levels.load(this.info?.load ?? 0), TEXT)
        })
      }
      if (this.info?.gainDb !== null && this.info?.gainDb !== undefined) {
        InfoFigure({
          name: this.infoParts($r('app.string.fpv_info_gain')).name,
          value: wholeNumber(this.info?.gainDb ?? 0),
          unit: this.infoParts($r('app.string.fpv_info_gain')).unit,
          color: TEXT
        })
      }
    }
  }

  @Builder
  FullscreenInfo() {
    if (this.controlsVisible && !this.goggles && this.infoDetail !== 0 && this.info !== null) {
      Stack({ alignContent: Alignment.TopStart }) {
        this.FullscreenInfoFor()
      }
      .width('100%').height('100%')
      .hitTestBehavior(HitTestMode.None)
      .transition(TransitionEffect.OPACITY.animation({ duration: INFO_FADE_MS, curve: Curve.EaseOut }))
    }
  }

  @Builder
  FullscreenInfoFor() {
    if (this.infoPlace() === 'split') {
      Row() {
        Column({ space: 5 }) {
          this.ChannelFiguresFor()
        }.alignItems(HorizontalAlign.Start).justifyContent(FlexAlign.End).height('100%')
        Blank()
        Column({ space: 5 }) {
          this.LinkFiguresFor()
        }.alignItems(HorizontalAlign.End).justifyContent(FlexAlign.End).height('100%')
      }.width('100%').height('100%')
        .padding({ left: 12, right: 12, bottom: FULLSCREEN_CONTROLS_CLEARANCE })
        .hitTestBehavior(HitTestMode.None)
    } else if (this.infoPlace() === 'left') {
      Row() {
        Column({ space: 5 }) {
          this.ChannelFiguresFor()
          this.LinkFiguresFor()
        }.alignItems(HorizontalAlign.Start).justifyContent(FlexAlign.End).height('100%')
        Blank()
      }.width('100%').height('100%').padding({ left: 12, bottom: FULLSCREEN_CONTROLS_CLEARANCE })
        .hitTestBehavior(HitTestMode.None)
    } else if (this.infoPlace() === 'right') {
      Row() {
        Blank()
        Column({ space: 5 }) {
          this.ChannelFiguresFor()
          this.LinkFiguresFor()
        }.alignItems(HorizontalAlign.End).justifyContent(FlexAlign.End).height('100%')
      }.width('100%').height('100%').padding({ right: 12, bottom: FULLSCREEN_CONTROLS_CLEARANCE })
        .hitTestBehavior(HitTestMode.None)
    } else {
      Column() {
        Blank()
        Row() {
          Flex({ wrap: FlexWrap.Wrap, alignItems: ItemAlign.Start,
            space: { main: LengthMetrics.vp(12), cross: LengthMetrics.vp(4) } }) {
            this.ChannelFiguresFor()
          }.layoutWeight(1)
          Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.End, alignItems: ItemAlign.End,
            space: { main: LengthMetrics.vp(12), cross: LengthMetrics.vp(4) } }) {
            this.LinkFiguresFor()
          }.layoutWeight(1)
        }.width('100%').padding({ left: 12, right: 12, bottom: FULLSCREEN_CONTROLS_CLEARANCE })
          .alignItems(VerticalAlign.Bottom)
      }.width('100%').height('100%').hitTestBehavior(HitTestMode.None)
    }
  }

  @Builder
  FullscreenRecord() {
    if (!this.goggles && this.controlsVisible &&
      (this.recordingVideo || this.saving || this.standard() || this.captureButton)) {
      Column({ space: 6 }) {
        if (this.recordingVideo || this.saving || this.standard()) {
          Button({ type: ButtonType.Circle }) {
            this.RecordIcon(true)
          }.width(44).height(44).padding(0).backgroundColor(Color.Transparent)
            .enabled(!this.saving)
            .opacity(this.saving ? 0.45 : 1)
            .accessibilityText(this.recordingVideo ? $r('app.string.fpv_record_stop') :
              this.saving ? $r('app.string.fpv_record_saving') : $r('app.string.fpv_record'))
            .onClick(() => {
              this.showControls();
              if (this.recordingVideo) {
                this.recordedStandard = this.lastStandard;
                this.stopVideo();
              } else {
                this.startVideo();
              }
            })
          if (this.recordingVideo) {
            Text(recordingTime(this.recordingSeconds))
              .fontColor(Color.White).fontSize(12).fontWeight(FontWeight.Medium)
              .fontFeature('"tnum" 1').maxLines(1)
              .padding({ left: 7, right: 7 }).height(22).borderRadius(11).backgroundColor('#A6000000')
              .hitTestBehavior(HitTestMode.None)
              .accessibilityText($r('app.string.recording_active', recordingTime(this.recordingSeconds)))
          }
        }
        if (this.captureButton) {
          Pill({
            label: this.fullscreenCaptureLabel(),
            available: this.captureButtonAvailable(),
            tall: 34,
            action: () => this.captureAction()
          })
        }
      }.position({ right: 8, top: 8 }).alignItems(HorizontalAlign.End)
        .transition(TransitionEffect.OPACITY.animation({ duration: INFO_FADE_MS, curve: Curve.EaseOut }))
    }
  }

  @Builder
  ClosedOverlay() {
    Stack({ alignContent: Alignment.TopStart }) {
      this.FullscreenInfo()
      this.VideoControls(true)
      this.FullscreenRecord()
      if (!this.standard()) {
        Column() {
          this.StatusLine()
        }.padding({ top: 8 + this.titleButtonHeight, left: 8, right: 8 })
          .hitTestBehavior(HitTestMode.Transparent)
      }
    }.width('100%').height('100%')
    .onHover((isHover: boolean) => this.onControlsHover(isHover))
  }

  @Builder
  CustomRate() {
    Stack() {
      Column().width('100%').height('100%').backgroundColor('#88000000')
        .onClick(() => { this.editingRate = false; })
      Scroll() {
        Column({ space: 16 }) {
          Text($r('app.string.fpv_dvr_bitrate_custom_title')).fontColor(TEXT).fontSize(18)
          TextInput({ text: this.customValue }).type(InputType.NUMBER_DECIMAL)
            .fontColor(TEXT).backgroundColor(FILL).onChange((v: string) => { this.customValue = v; })
          Row({ space: 12 }) {
            Pill({ label: $r('app.string.fpv_cancel'), action: () => { this.editingRate = false; } })
            Pill({ label: $r('app.string.fpv_save'), action: () => this.saveRate() })
          }
          Text($r('app.string.fpv_dvr_use_balanced')).fontColor(LIVE).fontSize(14).focusable(true).onClick(() => {
            this.selectQuality(1);
            this.editingRate = false;
          })
        }.width('100%').padding(22)
      }.width('94%').constraintSize({ maxWidth: 360, maxHeight: '94%' })
        .backgroundColor(PANEL).borderRadius(22).clip(true)
    }.width('100%').height('100%')
  }

  @Builder
  CustomKeep() {
    Stack() {
      Column().width('100%').height('100%').backgroundColor('#88000000')
        .onClick(() => { this.editingKeep = false; })
      Scroll() {
        Column({ space: 16 }) {
          Text($r('app.string.fpv_dvr_keep_custom_title')).fontColor(TEXT).fontSize(18)
          TextInput({ text: this.keepValue }).type(InputType.Number)
            .fontColor(TEXT).backgroundColor(FILL).onChange((v: string) => { this.keepValue = v; })
          Row({ space: 12 }) {
            Pill({ label: $r('app.string.fpv_cancel'), action: () => { this.editingKeep = false; } })
            Pill({ label: $r('app.string.fpv_save'), action: () => this.saveKeepValue() })
          }
        }.width('100%').padding(22)
      }.width('94%').constraintSize({ maxWidth: 360, maxHeight: '94%' })
        .backgroundColor(PANEL).borderRadius(22).clip(true)
    }.width('100%').height('100%')
  }

  build() {
    Stack() {
      Column().width('100%').height('100%').backgroundColor(Color.Black)
        .expandSafeArea([SafeAreaType.SYSTEM, SafeAreaType.CUTOUT])
        .hitTestBehavior(HitTestMode.None)
      XComponent({ type: XComponentType.SURFACE, controller: this.controller })
        .width('100%').height('100%')
        .onAreaChange((_old: Area, area: Area) => this.onSurfaceArea(area))
      if (this.menuOpen) {
        this.OpenMenu()
      } else {
        this.ClosedOverlay()
      }
      if (this.choosingQuality) {
        this.QualityPicker()
      }
      if (this.editingRate) {
        this.CustomRate()
      }
      if (this.choosingKeep) {
        this.KeepPicker()
      }
      if (this.editingKeep) {
        this.CustomKeep()
      }
    }.width('100%').height('100%').padding(this.symmetricCutoutPadding()).backgroundColor(Color.Black)
  }

  private symmetricCutoutPadding(): Padding {
    const side = Math.max(this.cutoutInsetLeft, this.cutoutInsetRight);
    return {
      left: this.getUIContext().px2vp(Math.max(0, side - this.cutoutInsetLeft)),
      right: this.getUIContext().px2vp(Math.max(0, side - this.cutoutInsetRight))
    };
  }
}
