import { RASTERS, RATES, VideoSource, sourceFor } from '../generated/Upstream';
import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { listFiles, openFiles, SavedFile } from './Files';
import { fileIo as fs, fileUri, picker, statfs } from '@kit.CoreFileKit';
import engine from 'libfpvmonitor.so';

interface Format {
  width: number;
  height: number;
  fps: number;
  hevc: boolean;
  min: number;
  max: number;
}

export const QUALITY: Resource[] = [$r('app.string.fpv_dvr_quality_low'), $r('app.string.fpv_dvr_quality_balanced'), $r('app.string.fpv_dvr_quality_best'), $r('app.string.fpv_dvr_quality_custom')];
const LEAST_FREE: number = 300000000;

export interface KeepResult {
  clips: string;
  deleted: number;
  deletedBytes: number;
}

function fileExists(path: string): boolean {
  try {
    return fs.accessSync(path);
  } catch (error) {
    engine.log('DVR: cannot access ' + path + ' ' + String(error));
    return false;
  }
}

export class Dvr {
  private formats: Format[] = [];
  private path: string = '';
  private saving: boolean = false;
  private mic: boolean = false;
  private startError: Resource | null = null;
  private directory: string;
  private downloads?: fileUri.FileUri;
  private context: common.UIAbilityContext;

  constructor(context: common.UIAbilityContext, directory: string) {
    this.context = context;
    this.directory = directory;
  }

  async prepareDownloads(): Promise<void> {
    try {
      this.downloads = undefined;
      const options = new picker.DocumentSaveOptions();
      options.pickerMode = picker.DocumentPickerMode.DOWNLOAD;
      const folders = await new picker.DocumentViewPicker(this.context).save(options);
      if (folders.length > 0) {
        const folder = new fileUri.FileUri(folders[0]);
        if (folder.path && (await fs.stat(folder.path)).isDirectory()) {
          this.downloads = folder;
          engine.log('DVR: download directory ' + folder.path);
        }
      }
    } catch (error) {
      engine.log('DVR: using app storage, downloads unavailable ' + String(error));
    }
  }

  private clipDirectories(): string[] {
    const local = this.directory;
    return this.downloads ? [this.downloads.path, local] : [local];
  }

  private clipFolder(): string {
    return this.downloads ? 'Download/fpvMONITOR' : this.text($r('app.string.private_movies'));
  }

  downloadDirectory(): string {
    return this.downloads ? this.downloads.path : '';
  }

  openDownloadFolder(fallback: () => void): void {
    if (!this.downloads) {
      fallback();
      return;
    }
    this.context.openLink('filemanager://openDirectory', { parameters: { fileUri: this.downloads.toString() } })
      .catch((error: BusinessError) => {
        engine.log('DVR: cannot open File Manager ' + error.message);
        fallback();
      });
  }

  openRecordings(): void {
    const folders = this.clipDirectories();
    const showList = (): void => {
      openFiles(this.context, folders, true, [], this.clipFolder());
    };
    if (!this.downloads) {
      showList();
      return;
    }
    // Old recordings and clips saved while Downloads was unavailable still need Export.
    const local = listFiles([this.directory], true, []).length > 0;
    if (local) {
      openFiles(this.context, folders, true, [], this.clipFolder(), () => this.openDownloadFolder(showList));
    } else {
      this.openDownloadFolder(showList);
    }
  }

  prepare(): void {
    for (const hevc of [true, false]) {
      for (const r of RASTERS) {
        const rates = engine.encoderRange(r[0], r[1], r[2], hevc);
        if (rates.length === 2) {
          this.formats.push({ width: r[0], height: r[1], fps: r[2], hevc, min: rates[0], max: rates[1] });
        }
      }
    }
    engine.log('DVR: ' + this.formats.length + ' supported video formats');
  }

  available(): boolean {
    return this.formats.length > 0;
  }

  private rate(index: number, encoder: Format, quality: number, custom: number): number {
    if (quality === 3) return custom >= encoder.min && custom <= encoder.max ? custom : 0;
    const rate = RATES[index][quality + (encoder.hevc ? 0 : 3)] * 1000000;
    return Math.max(encoder.min, Math.min(rate, encoder.max));
  }

  private text(resource: Resource, ...args: Array<string | number>): string {
    try {
      return this.context.resourceManager.getStringSync(resource.id, ...args);
    } catch (error) {
      engine.log('DVR resource text unavailable: ' + String(error));
      return '';
    }
  }

  private candidates(index: number): Format[] {
    const raster = RASTERS[index];
    return this.formats.filter((e: Format) =>
      e.width === raster[0] && e.height === raster[1] && e.fps === raster[2]);
  }

  supportsCustom(bits: number, hdz: boolean, wide: boolean, std: string): boolean {
    const standards = std ? [std] : hdz ? ['720p60', '540p60', '540p90', '1080p30'] : ['NTSC', 'PAL'];
    return standards.every((name: string) => {
      const source = sourceFor(name, wide);
      if (!source) return false;
      return source.rasters.some((index: number) =>
        this.candidates(index).some((encoder: Format) => bits >= encoder.min && bits <= encoder.max));
    });
  }

  label(quality: number, custom: number, hdz: boolean, wide: boolean, std: string): string {
    const title = this.text(QUALITY[quality]);
    if (quality === 3) return title + ' · ' + custom / 1000000 + ' Mb/s';
    const standards = std ? [std] : hdz ? ['720p60', '540p60', '540p90', '1080p30'] : ['NTSC', 'PAL'];
    const rates: number[] = [];
    for (const name of standards) {
      const source = sourceFor(name, wide);
      if (!source) continue;
      for (const index of source.rasters) {
        const encoders = this.candidates(index);
        if (encoders.length) {
          rates.push(this.rate(index, encoders[0], quality, custom) / 1000000);
          break;
        }
      }
    }
    if (rates.length !== standards.length) return title;
    const min = Math.min(...rates);
    const max = Math.max(...rates);
    let words = std + ' ' + min;
    if (!std && hdz) words = 'HDZero ' + min + (max === min ? '' : '–' + max);
    if (!std && !hdz) words = min === max ? 'NTSC/PAL ' + min : 'NTSC ' + rates[0] + ', PAL ' + rates[1];
    return title + ' · ' + words + ' Mb/s';
  }

  summary(): string {
    const clips = listFiles(this.clipDirectories(), true, []);
    let where = '';
    if (!clips.length) {
      where = this.text($r('app.string.empty_movies'), this.clipFolder());
    } else {
      let bytes = 0;
      let local = 0;
      for (const clip of clips) {
        bytes += clip.size;
        if (clip.path.startsWith(this.directory + '/')) local++;
      }
      const folder = this.downloads && local ?
        this.clipFolder() + ' + ' + this.text($r('app.string.private_storage')) : this.clipFolder();
      const summary = clips.length === 1 ? $r('app.string.one_movie') : $r('app.string.many_movies');
      where = this.text(summary, clips.length, (bytes / 1000000).toFixed(1), folder);
    }
    const free = this.freeBytes();
    return free > 0 ? where + '\n' + this.text($r('app.string.fpv_dvr_free'), this.sizeWords(free)) : where;
  }

  sizeWords(bytes: number): string {
    if (bytes >= 1000000000) return (bytes / 1000000000).toFixed(2) + ' GB';
    if (bytes >= 1000000) return (bytes / 1000000).toFixed(1) + ' MB';
    return this.text($r('app.string.file_bytes'), bytes);
  }

  private freeBytes(): number {
    try {
      return statfs.getFreeSizeSync(this.directory);
    } catch (error) {
      engine.log('DVR: free space unavailable ' + String(error));
      return 0;
    }
  }

  totalBytes(): number {
    let bytes = 0;
    for (const clip of listFiles(this.clipDirectories(), true, [])) {
      bytes += clip.size;
    }
    return bytes;
  }

  keepAndCount(gb: number): KeepResult {
    const clips: SavedFile[] = listFiles(this.clipDirectories(), true, []);
    let deleted = 0;
    let deletedBytes = 0;
    if (gb > 0 && clips.length > 1) {
      const byAge = clips.slice().sort((a: SavedFile, b: SavedFile) =>
        a.modified - b.modified || a.name.localeCompare(b.name));
      const limit = gb * 1000000000;
      let total = 0;
      for (const clip of byAge) total += clip.size;
      for (let i = 0; i < byAge.length - 1 && total > limit; i++) {
        try {
          fs.unlinkSync(byAge[i].path);
          total -= byAge[i].size;
          deleted++;
          deletedBytes += byAge[i].size;
        } catch (error) {
          engine.log('DVR: cannot delete ' + byAge[i].path + ' ' + String(error));
        }
      }
    }
    return { clips: this.summary(), deleted: deleted, deletedBytes: deletedBytes };
  }

  recordingFailure(starting: boolean): Resource {
    if (this.startError !== null) {
      const error = this.startError;
      this.startError = null;
      return error;
    }
    const cause = engine.recordingError();
    engine.log('DVR: ' + cause);
    if (cause.includes('storage_low') || cause.includes('storage is almost full')) {
      return $r('app.string.fpv_dvr_storage_low');
    }
    if (cause.includes('Create recording file')) return $r('app.string.fpv_dvr_cannot_create');
    if (cause.includes('No encoder')) return $r('app.string.fpv_dvr_no_encoder');
    if (cause.includes('No pictures')) return $r('app.string.fpv_dvr_no_pictures');
    if (cause.includes('timed out')) return $r('app.string.fpv_dvr_encoder_stuck');
    if (cause.includes('Submit picture')) return $r('app.string.fpv_dvr_encoder_refused');
    return starting ? $r('app.string.fpv_dvr_cannot_start') : $r('app.string.fpv_dvr_cannot_publish');
  }

  start(std: string, wide: boolean, quality: number, custom: number, osd: boolean, mic: boolean): boolean {
    const source = sourceFor(std, wide);
    if (this.path || !source) return false;
    this.startError = null;
    this.mic = mic;
    const free = this.freeBytes();
    if (free > 0 && free < LEAST_FREE) {
      this.startError = $r('app.string.fpv_dvr_storage_low');
      engine.log('DVR: storage is almost full');
      return false;
    }
    for (const folder of this.clipDirectories()) {
      const path = folder + '/fpvMONITOR-' + Date.now() + '.mp4';
      if (fileExists(path)) continue;
      if (this.startIn(path, source, quality, custom, osd, mic)) {
        engine.log('DVR: recording ' + path);
        return true;
      }
      if (!engine.recordingError().includes('Create recording file')) break;
      engine.log('DVR: ' + folder + ' ' + engine.recordingError());
      this.downloads = undefined;
    }
    return false;
  }

  private startIn(path: string, source: VideoSource, quality: number, custom: number, osd: boolean,
    mic: boolean): boolean {
    for (const hevc of [true, false]) {
      for (const index of source.rasters) {
        const encoder = this.candidates(index).find((e: Format) => e.hevc === hevc);
        if (!encoder) continue;
        const rate = this.rate(index, encoder, quality, custom);
        if (rate && engine.startRecording(path, source.width, source.height, encoder.width, encoder.height,
          encoder.fps, rate, encoder.hevc, osd, mic)) {
          this.path = path;
          return true;
        }
        if (rate && engine.recordingError().includes('Create recording file')) return false;
      }
    }
    return false;
  }

  ended(): boolean {
    return !!this.path && !this.saving && engine.recordingEnded();
  }

  async stop(): Promise<string> {
    if (!this.path || this.saving) return '';
    this.saving = true;
    try {
      await engine.stopRecording();
      const error = engine.recordingError();
      const folder = this.path.startsWith(this.directory + '/') ? this.text($r('app.string.private_movies')) : 'Download/fpvMONITOR';
      const saved = folder + this.path.substring(this.path.lastIndexOf('/'));
      if (fileExists(this.path)) {
        engine.log('DVR: saved ' + this.path);
        let said = this.text($r('app.string.fpv_dvr_saved'), saved);
        if (error) {
          const reason = this.text(this.recordingFailure(false));
          said = this.text($r('app.string.fpv_dvr_cut_short'), reason, saved);
        }
        if (this.mic && engine.recordingMicFailed()) {
          return this.text($r('app.string.fpv_dvr_mic_failed'), said);
        }
        return said;
      }
      if (error) return this.text(this.recordingFailure(false));
      return this.text($r('app.string.fpv_dvr_no_pictures'));
    } finally {
      this.path = '';
      this.mic = false;
      this.saving = false;
    }
  }
}
