import { Defaults } from '../generated/Upstream';
import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';

export enum UsbMode {
  AUTO = 0,
  USB3 = 1,
  USB2 = 2
}

export class Settings {
  private prefs: preferences.Preferences;

  channelMhz: number = Defaults.channelMhz;
  band: string = Defaults.band;
  hdzero: boolean = Defaults.hdzero;

  wide: boolean = Defaults.wide;
  hdzWide: boolean = Defaults.hdzWide;
  fit: number = Defaults.fit;
  scale: number = Defaults.scale;
  goggles: boolean = Defaults.goggles;
  infoDetail: number = Defaults.infoDetail;
  gogglesScale: number = Defaults.gogglesScale;
  eyeSpacing: number = Defaults.eyeSpacing;
  eyeOffsetX: number = Defaults.eyeOffsetX;
  eyeOffsetY: number = Defaults.eyeOffsetY;
  brightnessSet: boolean = Defaults.brightnessSet;
  brightness: number = Defaults.brightness;

  comb: boolean = Defaults.comb;
  smoothLines: boolean = Defaults.smoothLines;
  holdTorn: boolean = Defaults.holdTorn;
  holdFrames: number = 2;
  autoLevels: boolean = Defaults.autoLevels;
  noiseFilter: boolean = Defaults.noiseFilter;
  weakSignal: boolean = Defaults.weakSignal;
  maxScreenHz: boolean = Defaults.maxScreenHz;
  vsync: boolean = Defaults.vsync;
  osd: boolean = Defaults.osd;
  hdzHide: boolean = Defaults.hdzHide;

  sampleRate: number = Defaults.sampleRate;
  usbMode: number = UsbMode.AUTO;
  usb3Chances: number = 1;
  diversityMode: number = Defaults.diversityMode;
  offsetTune: boolean = Defaults.offsetTune;
  blindSpotRepair: boolean = Defaults.blindSpotRepair;
  gainAuto: boolean = Defaults.gainAuto;
  gainDb: number = Defaults.gainDb;
  captureButton: boolean = false;

  spectrumSystem: number = Defaults.spectrumSystem;
  djiModel: number = Defaults.djiModel;

  autoRecord: boolean = Defaults.autoRecord;
  dvrOsd: boolean = Defaults.dvrOsd;
  dvrMic: boolean = Defaults.dvrMic;
  quality: number = Defaults.quality;
  bitrate: number = Defaults.bitrate;
  dvrKeepGb: number = Defaults.dvrKeepGb;

  constructor(context: common.Context) {
    this.prefs = preferences.getPreferencesSync(context, { name: 'fpvmonitor_settings' });
    this.load();
  }

  private getBoolean(key: string, fallback: boolean): boolean {
    try {
      return this.prefs.getSync(key, fallback) as boolean;
    } catch (error) {
      return fallback;
    }
  }

  private getNumber(key: string, fallback: number): number {
    try {
      return this.prefs.getSync(key, fallback) as number;
    } catch (error) {
      return fallback;
    }
  }

  private getString(key: string, fallback: string): string {
    try {
      return this.prefs.getSync(key, fallback) as string;
    } catch (error) {
      return fallback;
    }
  }

  private put(key: string, value: boolean | number | string): void {
    try {
      this.prefs.putSync(key, value);
    } catch (error) {
    }
  }

  private load(): void {
    this.autoRecord = this.getBoolean('auto_record', Defaults.autoRecord);
    this.dvrOsd = this.getBoolean('dvr_osd', Defaults.dvrOsd);
    this.dvrMic = this.getBoolean('dvr_mic', Defaults.dvrMic);
    this.quality = this.getNumber('dvr_quality', Defaults.quality);
    this.bitrate = this.getNumber('dvr_bitrate', Defaults.bitrate);
    this.channelMhz = this.getNumber('channel_mhz', Defaults.channelMhz);
    this.band = this.getString('band', Defaults.band);
    this.hdzero = this.getBoolean('hdzero', Defaults.hdzero);
    this.wide = this.getBoolean('wide', Defaults.wide);
    this.hdzWide = this.getBoolean('hdz_wide', Defaults.hdzWide);
    this.fit = this.getNumber('fit', Defaults.fit);
    this.scale = this.getNumber('scale', Defaults.scale);
    this.goggles = this.getBoolean('goggles', Defaults.goggles);
    this.infoDetail = this.getNumber('info_detail', Defaults.infoDetail);
    if (this.infoDetail < 0 || this.infoDetail > 2) this.infoDetail = Defaults.infoDetail;
    this.gogglesScale = this.getNumber('goggles_scale', Defaults.gogglesScale);
    this.eyeSpacing = this.getNumber('eye_spacing', Defaults.eyeSpacing);
    this.eyeOffsetX = this.getNumber('eye_offset_x', Defaults.eyeOffsetX);
    this.eyeOffsetY = this.getNumber('eye_offset_y', Defaults.eyeOffsetY);
    this.brightnessSet = this.getBoolean('brightness_set', Defaults.brightnessSet);
    this.brightness = this.getNumber('brightness', Defaults.brightness);
    this.comb = this.getBoolean('luma_comb', Defaults.comb);
    this.smoothLines = this.getBoolean('smooth_lines', Defaults.smoothLines);
    this.holdTorn = this.getBoolean('hold_torn', Defaults.holdTorn);
    const storedHoldFrames = this.getNumber('hold_frames', -1);
    this.holdFrames = storedHoldFrames >= 0 && storedHoldFrames <= 2 ? storedHoldFrames :
      (this.holdTorn ? 2 : 0);
    this.autoLevels = this.getBoolean('auto_levels', Defaults.autoLevels);
    this.noiseFilter = this.getBoolean('noise_filter', Defaults.noiseFilter);
    this.weakSignal = this.getBoolean('weak_signal', Defaults.weakSignal);
    this.maxScreenHz = this.getBoolean('max_screen_hz', Defaults.maxScreenHz);
    this.vsync = this.getBoolean('vsync', Defaults.vsync);
    this.osd = this.getBoolean('hdz_osd', Defaults.osd);
    this.hdzHide = this.getBoolean('hdz_hide', Defaults.hdzHide);
    const storedSampleRate = this.getNumber('sample_rate', -1);
    this.sampleRate = storedSampleRate >= 0 && storedSampleRate <= 2 ? storedSampleRate :
      (this.getBoolean('rate40', true) ? 0 : 2);
    const storedUsbMode = this.getNumber('usb_mode', UsbMode.AUTO);
    this.usbMode = storedUsbMode >= UsbMode.AUTO && storedUsbMode <= UsbMode.USB2 ? storedUsbMode : UsbMode.AUTO;
    const storedUsb3Chances = this.getNumber('usb3_chances', 1);
    this.usb3Chances = Math.max(0, Math.min(2, storedUsb3Chances));
    this.diversityMode = this.getNumber('diversity_mode', Defaults.diversityMode);
    if (this.diversityMode === 0) this.diversityMode = 2; // Legacy Off maps to Best.
    this.offsetTune = this.getBoolean('offset_tune', Defaults.offsetTune);
    this.blindSpotRepair = this.getBoolean('blind_spot_repair', Defaults.blindSpotRepair);
    this.gainAuto = this.getBoolean('gain_auto', Defaults.gainAuto);
    this.gainDb = this.getNumber('gain_db', Defaults.gainDb);
    this.captureButton = this.getBoolean('capture_button', false);
    this.spectrumSystem = this.getNumber('spectrum_marks', Defaults.spectrumSystem);
    this.djiModel = this.getNumber('dji_model', Defaults.djiModel);
    this.dvrKeepGb = this.getNumber('dvr_keep_gb', Defaults.dvrKeepGb);
  }

  save(): void {
    this.put('auto_record', this.autoRecord);
    this.put('dvr_osd', this.dvrOsd);
    this.put('dvr_mic', this.dvrMic);
    this.put('dvr_quality', this.quality);
    this.put('dvr_bitrate', this.bitrate);
    this.put('dvr_keep_gb', this.dvrKeepGb);
    this.put('channel_mhz', this.channelMhz);
    this.put('band', this.band);
    this.put('hdzero', this.hdzero);
    this.put('wide', this.wide);
    this.put('hdz_wide', this.hdzWide);
    this.put('fit', this.fit);
    this.put('scale', this.scale);
    this.put('goggles', this.goggles);
    this.put('info_detail', this.infoDetail);
    this.put('goggles_scale', this.gogglesScale);
    this.put('eye_spacing', this.eyeSpacing);
    this.put('eye_offset_x', this.eyeOffsetX);
    this.put('eye_offset_y', this.eyeOffsetY);
    this.put('brightness_set', this.brightnessSet);
    this.put('brightness', this.brightness);
    this.put('luma_comb', this.comb);
    this.put('smooth_lines', this.smoothLines);
    this.put('hold_torn', this.holdFrames > 0);
    this.put('hold_frames', this.holdFrames);
    this.put('auto_levels', this.autoLevels);
    this.put('noise_filter', this.noiseFilter);
    this.put('weak_signal', this.weakSignal);
    this.put('max_screen_hz', this.maxScreenHz);
    this.put('vsync', this.vsync);
    this.put('hdz_osd', this.osd);
    this.put('hdz_hide', this.hdzHide);
    this.put('sample_rate', this.sampleRate);
    this.put('usb_mode', this.usbMode);
    this.put('usb3_chances', this.usb3Chances);
    this.put('diversity_mode', this.diversityMode);
    this.put('offset_tune', this.offsetTune);
    this.put('blind_spot_repair', this.blindSpotRepair);
    this.put('gain_auto', this.gainAuto);
    this.put('gain_db', this.gainDb);
    this.put('capture_button', this.captureButton);
    this.put('spectrum_marks', this.spectrumSystem);
    this.put('dji_model', this.djiModel);
    this.prefs.flush().then(() => {
    }).catch(() => {
    });
  }

  aspect(): number {
    const widePicture: boolean = this.hdzero ? this.hdzWide : this.wide;
    return widePicture ? 16.0 / 9.0 : 4.0 / 3.0;
  }

  choose(channelMhz: number, band: string, hdzero: boolean): void {
    this.channelMhz = channelMhz;
    this.band = band;
    this.hdzero = hdzero;
    this.save();
  }

  summary(): string {
    return [
      'channel_mhz=' + this.channelMhz,
      'band=' + this.band,
      'hdzero=' + this.hdzero,
      'wide=' + this.wide,
      'hdz_wide=' + this.hdzWide,
      'fit=' + this.fit,
      'scale=' + this.scale,
      'goggles=' + this.goggles,
      'info_detail=' + this.infoDetail,
      'goggles_scale=' + this.gogglesScale,
      'eye_spacing=' + this.eyeSpacing,
      'eye_offset_x=' + this.eyeOffsetX,
      'eye_offset_y=' + this.eyeOffsetY,
      'brightness_set=' + this.brightnessSet,
      'brightness=' + this.brightness,
      'luma_comb=' + this.comb,
      'smooth_lines=' + this.smoothLines,
      'hold_torn=' + this.holdTorn,
      'hold_frames=' + this.holdFrames,
      'auto_levels=' + this.autoLevels,
      'noise_filter=' + this.noiseFilter,
      'weak_signal=' + this.weakSignal,
      'max_screen_hz=' + this.maxScreenHz,
      'vsync=' + this.vsync,
      'hdz_osd=' + this.osd,
      'hdz_hide=' + this.hdzHide,
      'sample_rate=' + this.sampleRate,
      'usb_mode=' + this.usbMode,
      'usb3_chances=' + this.usb3Chances,
      'diversity_mode=' + this.diversityMode,
      'offset_tune=' + this.offsetTune,
      'blind_spot_repair=' + this.blindSpotRepair,
      'gain_auto=' + this.gainAuto,
      'gain_db=' + this.gainDb,
      'capture_button=' + this.captureButton,
      'spectrum_marks=' + this.spectrumSystem,
      'dji_model=' + this.djiModel,
      'auto_record=' + this.autoRecord,
      'dvr_osd=' + this.dvrOsd,
      'dvr_mic=' + this.dvrMic,
      'dvr_quality=' + this.quality,
      'dvr_bitrate=' + this.bitrate,
      'dvr_keep_gb=' + this.dvrKeepGb
    ].join(', ');
  }
}
