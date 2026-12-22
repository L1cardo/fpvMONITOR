import { zlib } from '@kit.BasicServicesKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import engine from 'libfpvmonitor.so';

interface CaptureMetadata {
  samples?: number;
  bank_samples?: number;
  left_out?: number;
  pk48?: string;
  seq?: string;
  cut_short?: boolean;
}

export interface CaptureResult {
  message: Resource;
  leftOutPercent: number;
}

async function removeFile(path: string): Promise<void> {
  try {
    await fs.unlink(path);
  } catch (error) {
    engine.log('IQ cleanup: ' + String(error));
  }
}

function leftOutPercent(meta: CaptureMetadata): number {
  const left = meta.left_out ?? 0;
  if (left <= 0) {
    return 0;
  }
  const bank = Math.max(1, meta.bank_samples ?? 1);
  const kept = Math.ceil((meta.samples ?? 0) / bank);
  return Math.max(1, Math.round(100 * left / (kept + left)));
}

// The radio writes the capture packed as pk48. Keep its files available for export if ZIP creation fails.
export function writeLogFile(path: string, log: string, header: string = ''): void {
  let file: fs.File | null = null;
  try {
    const opened = fs.openSync(path, fs.OpenMode.CREATE | fs.OpenMode.TRUNC | fs.OpenMode.WRITE_ONLY);
    file = opened;
    if (header) fs.writeSync(opened.fd, header);
    fs.writeSync(opened.fd, fs.readTextSync(log));
  } catch (error) {
    throw new Error(String(error));
  } finally {
    if (file !== null) {
      try {
        fs.closeSync(file);
      } catch (error) {
      }
    }
  }
}

export async function archiveCapture(prefix: string, log: string, header: string = ''): Promise<CaptureResult> {
  const name = prefix.substring(prefix.lastIndexOf('/') + 1);
  const temp = prefix + '.work';
  try {
    const meta = JSON.parse(await fs.readText(prefix + '.json')) as CaptureMetadata;
    const pk48 = prefix + '.pk48';
    if ((await fs.stat(pk48)).size === 0) throw new Error('Incomplete IQ capture');
    const originals = [prefix + '.json', pk48];
    const packed = temp + '/' + name;
    const archive = temp + '/archive.zip';
    await fs.mkdir(temp);
    await fs.copyFile(pk48, packed + '.pk48');
    await fs.copyFile(prefix + '.json', packed + '.json');
    const entries = [packed + '.pk48', packed + '.json', packed + '-log.txt'];
    if (meta.seq) {
      const seq = prefix + '.seq';
      try {
        await fs.stat(seq);
        await fs.copyFile(seq, packed + '.seq');
        entries.push(packed + '.seq');
        originals.push(seq);
      } catch (error) {
        engine.log('IQ sequence unavailable: ' + String(error));
      }
    }
    writeLogFile(packed + '-log.txt', log, header);
    await zlib.compressFiles(entries, archive, { level: zlib.CompressLevel.COMPRESS_LEVEL_NO_COMPRESSION });
    if ((await fs.stat(archive)).size < (await fs.stat(packed + '.pk48')).size) {
      throw new Error('Incomplete IQ archive');
    }
    await fs.rename(archive, prefix + '.zip');
    for (const raw of originals) await removeFile(raw);
    return {
      message: meta.cut_short ? $r('app.string.partial_capture', name + '.zip') :
        $r('app.string.fpv_dvr_saved', name + '.zip'),
      leftOutPercent: leftOutPercent(meta)
    };
  } catch (error) {
    engine.log('IQ archive failed: ' + String(error));
    throw new Error(String(error));
  } finally {
    try {
      await fs.rmdir(temp);
    } catch (error) {
      engine.log('IQ temporary directory: ' + String(error));
    }
  }
}
