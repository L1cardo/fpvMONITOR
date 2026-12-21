import { zlib } from '@kit.BasicServicesKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import engine from 'libfpvdroid.so';

interface CaptureMetadata {
  samples: number;
  bank_samples: number;
  format: string;
  path: string;
  path_b?: string;
  pk48?: string;
  dma?: number;
  seq?: string;
  cut_short?: boolean;
}

async function removeFile(path: string): Promise<void> {
  try {
    await fs.unlink(path);
  } catch (error) {
    engine.log('IQ cleanup: ' + String(error));
  }
}

// Keep the radio's files available for export if either packing or ZIP creation fails.
export async function archiveCapture(prefix: string, log: string): Promise<Resource> {
  const name = prefix.substring(prefix.lastIndexOf('/') + 1);
  const temp = prefix + '.work';
  try {
    const meta = JSON.parse(await fs.readText(prefix + '.json')) as CaptureMetadata;
    const both = !!meta.path_b;
    const originals = [prefix + '.json', prefix + '.cs16'];
    if (both) {
      const second = prefix + '_b.cs16';
      if ((await fs.stat(second)).size !== meta.samples * 4) throw new Error('Incomplete antenna B data');
      originals.push(second);
    }
    const packed = temp + '/' + name;
    const archive = temp + '/archive.zip';
    await fs.mkdir(temp);
    const ok = await engine.packCapture(prefix, packed + '.pk48', meta.samples, meta.bank_samples, both);
    if (!ok) throw new Error('Could not pack IQ samples');
    meta.format = 'pk48';
    meta.pk48 = name + '.pk48';
    meta.path = both ? 'ab' : 'a';
    if (both) meta.dma = 4;
    meta.path_b = undefined;
    const entries = [packed + '.pk48', packed + '.json', packed + '-log.txt'];
    if (meta.seq) {
      meta.seq = name + '.seq';
      await fs.copyFile(prefix + '.seq', packed + '.seq');
      entries.push(packed + '.seq');
      originals.push(prefix + '.seq');
    }
    const file = await fs.open(packed + '.json', fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY);
    try {
      await fs.write(file.fd, JSON.stringify(meta) + '\n');
    } finally {
      await fs.close(file);
    }
    await fs.copyFile(log, packed + '-log.txt');
    await zlib.compressFiles(entries, archive, { level: zlib.CompressLevel.COMPRESS_LEVEL_NO_COMPRESSION });
    if ((await fs.stat(archive)).size < (await fs.stat(packed + '.pk48')).size) {
      throw new Error('Incomplete IQ archive');
    }
    await fs.rename(archive, prefix + '.zip');
    for (const raw of originals) await removeFile(raw);
    return meta.cut_short ? $r('app.string.partial_capture', name + '.zip') : $r('app.string.fpv_dvr_saved', name + '.zip');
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
