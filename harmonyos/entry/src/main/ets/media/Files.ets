import { common } from '@kit.AbilityKit';
import { UIContext } from '@kit.ArkUI';
import { fileIo as fs, fileUri, picker } from '@kit.CoreFileKit';
import { filePreview } from '@kit.PreviewKit';
import engine from 'libfpvmonitor.so';

export interface SavedFile {
  name: string;
  path: string;
  size: number;
  modified: number;
}

function resourceText(context: common.UIAbilityContext, resource: Resource, ...args: Array<string | number>): string {
  try {
    return context.resourceManager.getStringSync(resource.id, ...args);
  } catch (error) {
    engine.log('Resource text unavailable: ' + String(error));
    return '';
  }
}

function mainUiContext(context: common.UIAbilityContext): UIContext | null {
  try {
    return context.windowStage.getMainWindowSync().getUIContext();
  } catch (error) {
    engine.log('Main UI context unavailable: ' + String(error));
    return null;
  }
}

function sizeText(context: common.UIAbilityContext, bytes: number): string {
  if (bytes >= 1000000000) {
    return (bytes / 1000000000).toFixed(2) + ' GB';
  }
  if (bytes >= 1000000) {
    return (bytes / 1000000).toFixed(1) + ' MB';
  }
  return resourceText(context, $r('app.string.file_bytes'), bytes);
}

function notify(ui: UIContext, message: ResourceStr): void {
  // The page may have closed during a large export.
  try {
    ui.getPromptAction().showToast({ message });
  } catch (error) {
    engine.log('File notification unavailable: ' + String(error));
  }
}

async function exportFile(context: common.UIAbilityContext, ui: UIContext, file: SavedFile): Promise<void> {
  try {
    const options = new picker.DocumentSaveOptions();
    options.newFileNames = [file.name];
    const destinations = await new picker.DocumentViewPicker(context).save(options);
    if (!destinations.length) {
      return;
    }
    const target = await fs.open(destinations[0], fs.OpenMode.WRITE_ONLY);
    try {
      // The picker creates an empty file. Never truncate a populated destination.
      if ((await fs.stat(target.fd)).size !== 0) {
        notify(ui, $r('app.string.new_file'));
        return;
      }
      notify(ui, resourceText(context, $r('app.string.exporting'), file.name));
      await fs.copyFile(file.path, target.fd);
      await fs.fsync(target.fd);
      if ((await fs.stat(target.fd)).size !== file.size) {
        throw new Error('Incomplete copy');
      }
    } finally {
      await fs.close(target);
    }
    notify(ui, resourceText(context, $r('app.string.exported'), file.name));
  } catch (error) {
    engine.log('Export ' + file.name + ': ' + String(error));
    notify(ui, resourceText(context, $r('app.string.export_error'), file.name));
  }
}

async function previewFile(context: common.UIAbilityContext, ui: UIContext, file: SavedFile, video: boolean): Promise<void> {
  try {
    if (canIUse('SystemCapability.FileManagement.FilePreview.Core')) {
      await filePreview.openPreview(context, {
        uri: fileUri.getUriFromPath(file.path),
        title: file.name,
        mimeType: video ? 'video/mp4' : 'text/plain'
      });
    }
  } catch (error) {
    engine.log('Preview ' + file.name + ': ' + String(error));
    notify(ui, resourceText(context, $r('app.string.preview_error'), file.name));
  }
}

function showFile(context: common.UIAbilityContext, ui: UIContext, file: SavedFile): void {
  const buttons: AlertDialogButtonOptions[] = [];
  const video = file.name.toLowerCase().endsWith('.mp4');
  let message = sizeText(context, file.size);
  if (canIUse('SystemCapability.FileManagement.FilePreview.Core') &&
    (video || file.name.endsWith('.txt') || file.name.endsWith('.log'))) {
    buttons.push({
      value: video ? $r('app.string.file_play') : $r('app.string.file_view'),
      action: () => { previewFile(context, ui, file, video); }
    });
  } else if (file.name.endsWith('.json')) {
    try {
      message += '\n\n' + fs.readTextSync(file.path, { length: Math.min(file.size, 8192) });
    } catch (error) {
      engine.log('Read ' + file.name + ': ' + String(error));
    }
  } else if (file.name.endsWith('.cs16')) {
    message += ' · ' + resourceText(context, $r('app.string.antenna_samples'),
      file.name.endsWith('_b.cs16') ? 'B' : 'A');
  } else if (file.name.endsWith('.pk48')) {
    message += ' · ' + resourceText(context, $r('app.string.pk48_samples'));
  } else if (file.name.endsWith('.seq')) {
    message += ' · ' + resourceText(context, $r('app.string.bank_sequence'));
  }
  buttons.push({ value: $r('app.string.file_export'), action: () => { exportFile(context, ui, file); } });
  buttons.push({ value: $r('app.string.fpv_cancel'), action: () => {} });
  ui.showAlertDialog({ title: file.name, message, buttons });
}

export function listFiles(directories: string[], dvr: boolean, writing: string[]): SavedFile[] {
  const files: SavedFile[] = [];
  for (const directory of directories) {
    let names: string[];
    try {
      names = fs.listFileSync(directory);
    } catch (error) {
      engine.log('Cannot list ' + directory + ': ' + String(error));
      continue;
    }
    for (const name of names) {
      const path = directory + '/' + name;
      const video = name.toLowerCase().endsWith('.mp4');
      if (writing.includes(path) || name.endsWith('.part') || (dvr ? !video : video)) {
        continue;
      }
      try {
        const stat = fs.statSync(path);
        if (stat.isFile() && (!dvr || stat.size > 0)) {
          files.push({ name, path, size: stat.size, modified: stat.mtime });
        }
      } catch (error) {
        engine.log('Cannot inspect ' + name + ': ' + String(error));
      }
    }
  }
  return files;
}

export function openFiles(context: common.UIAbilityContext, directories: string[], dvr: boolean,
  writing: string[], folder: string, openDownloads?: () => void): void {
  const ui = mainUiContext(context);
  if (ui === null) {
    return;
  }
  const files = listFiles(directories, dvr, writing);
  if (files.length === 0 && !openDownloads) {
    notify(ui, dvr ? $r('app.string.fpv_dvr_no_clips') : $r('app.string.empty_captures'));
    return;
  }
  files.sort((a: SavedFile, b: SavedFile) => b.modified - a.modified || b.name.localeCompare(a.name));
  const sheets: SheetInfo[] = files.map((file: SavedFile): SheetInfo => {
    return {
      title: file.name + '  ·  ' + sizeText(context, file.size) +
        (dvr && file.path.startsWith(context.filesDir + '/') ? ' · ' + resourceText(context, $r('app.string.private_storage')) : ''),
      action: () => { showFile(context, ui, file); }
    };
  });
  if (openDownloads) {
    sheets.unshift({ title: $r('app.string.file_manager'), action: openDownloads });
  }
  ui.showActionSheet({
    title: dvr ? $r('app.string.fpv_dvr_recordings') : $r('app.string.capture_list'),
    message: folder,
    sheets,
    confirm: { value: $r('app.string.file_close'), action: () => {} }
  });
}
