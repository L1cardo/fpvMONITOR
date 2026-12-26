import { util } from '@kit.ArkTS';
import { fileIo as fs } from '@kit.CoreFileKit';
import engine from 'libfpvmonitor.so';

interface CaptureMetadata {
  samples?: number;
  bank_samples?: number;
  left_out?: number;
  pk48?: string;
  pk48_bytes?: number;
  pk48_crc32?: number;
  seq?: string;
  cut_short?: boolean;
}

export interface CaptureResult {
  name: string;
  partial: boolean;
  leftOutPercent: number;
}

interface ZipEntry {
  name: string;
  crc: number;
  size: number;
  at: number;
}

interface ZipPart {
  name: string;
  data: Uint8Array;
}

const LOCAL_HEADER: number = 30;
const CENTRAL_HEADER: number = 46;
const END_RECORD: number = 22;
const VERSION: number = 20;
const STORED: number = 0;
const MOST_BYTES: number = 0xF0000000;
const LEFTOVER: RegExp = new RegExp('^rec-\\d{8}-\\d{6}(-\\d+)?\\.(json|seq|zip\\.part)$');

let crcTable: Uint32Array | null = null;

function table(): Uint32Array {
  if (crcTable !== null) {
    return crcTable;
  }
  const made = new Uint32Array(256);
  for (let n = 0; n < 256; n++) {
    let c = n;
    for (let k = 0; k < 8; k++) {
      c = (c & 1) !== 0 ? (0xEDB88320 ^ (c >>> 1)) : (c >>> 1);
    }
    made[n] = c >>> 0;
  }
  crcTable = made;
  return made;
}

function crc32(data: Uint8Array): number {
  const lookup = table();
  let crc = 0xFFFFFFFF;
  for (let i = 0; i < data.length; i++) {
    crc = (crc >>> 8) ^ lookup[(crc ^ data[i]) & 0xFF];
  }
  return (crc ^ 0xFFFFFFFF) >>> 0;
}

function utf8(text: string): Uint8Array {
  return util.TextEncoder.create('utf-8').encodeInto(text);
}

function removeFile(path: string): void {
  try {
    fs.unlinkSync(path);
  } catch (error) {
  }
}

function fileExists(path: string): boolean {
  try {
    return fs.accessSync(path);
  } catch (error) {
    return false;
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

function readBytes(path: string): Uint8Array {
  let file: fs.File | null = null;
  try {
    file = fs.openSync(path, fs.OpenMode.READ_ONLY);
    const size = fs.statSync(file.fd).size;
    const data = new Uint8Array(size);
    let read = 0;
    while (read < size) {
      const chunk = new ArrayBuffer(size - read);
      const count = fs.readSync(file.fd, chunk);
      if (count <= 0) {
        break;
      }
      data.set(new Uint8Array(chunk, 0, count), read);
      read += count;
    }
    if (read !== size) {
      throw new Error('Incomplete read of ' + path);
    }
    return data;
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

function writeAll(fd: number, data: Uint8Array): void {
  try {
    const written = fs.writeSync(fd, data.buffer.slice(data.byteOffset, data.byteOffset + data.byteLength));
    if (written !== data.byteLength) {
      throw new Error('Incomplete write');
    }
  } catch (error) {
    throw new Error(String(error));
  }
}

function dosTime(date: Date): number[] {
  const time = ((date.getHours() << 11) | (date.getMinutes() << 5) | (date.getSeconds() >> 1)) & 0xFFFF;
  const day = (((Math.max(1980, date.getFullYear()) - 1980) << 9) |
    ((date.getMonth() + 1) << 5) | date.getDate()) & 0xFFFF;
  return [time, day];
}

function headerBytes(entry: ZipEntry, time: number, day: number, local: boolean): Uint8Array {
  const name = utf8(entry.name);
  const size = local ? LOCAL_HEADER + name.length : CENTRAL_HEADER + name.length;
  const buffer = new ArrayBuffer(size);
  const view = new DataView(buffer);
  if (local) {
    view.setUint32(0, 0x04034B50, true);
    view.setUint16(4, VERSION, true);
    view.setUint16(6, 0, true);
    view.setUint16(8, STORED, true);
    view.setUint16(10, time, true);
    view.setUint16(12, day, true);
    view.setUint32(14, entry.crc >>> 0, true);
    view.setUint32(18, entry.size >>> 0, true);
    view.setUint32(22, entry.size >>> 0, true);
    view.setUint16(26, name.length, true);
    view.setUint16(28, 0, true);
    new Uint8Array(buffer, LOCAL_HEADER).set(name);
  } else {
    view.setUint32(0, 0x02014B50, true);
    view.setUint16(4, VERSION, true);
    view.setUint16(6, VERSION, true);
    view.setUint16(8, 0, true);
    view.setUint16(10, STORED, true);
    view.setUint16(12, time, true);
    view.setUint16(14, day, true);
    view.setUint32(16, entry.crc >>> 0, true);
    view.setUint32(20, entry.size >>> 0, true);
    view.setUint32(24, entry.size >>> 0, true);
    view.setUint16(28, name.length, true);
    view.setUint16(30, 0, true);
    view.setUint16(32, 0, true);
    view.setUint16(34, 0, true);
    view.setUint16(36, 0, true);
    view.setUint32(38, 0, true);
    view.setUint32(42, entry.at >>> 0, true);
    new Uint8Array(buffer, CENTRAL_HEADER).set(name);
  }
  return new Uint8Array(buffer);
}

export function writeLogFile(path: string, log: string, header: string = ''): void {
  let file: fs.File | null = null;
  try {
    const opened = fs.openSync(path, fs.OpenMode.CREATE | fs.OpenMode.TRUNC | fs.OpenMode.WRITE_ONLY);
    file = opened;
    if (header) fs.writeSync(opened.fd, header);
    fs.writeSync(opened.fd, fs.readTextSync(log));
    fs.fsyncSync(opened.fd);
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

function clearLeftovers(directory: string): void {
  let names: string[];
  try {
    names = fs.listFileSync(directory);
  } catch (error) {
    return;
  }
  for (const name of names) {
    if (!LEFTOVER.test(name)) continue;
    removeFile(directory + '/' + name);
  }
}

export class CaptureZip {
  readonly name: string;
  readonly prefix: string;
  readonly zipPath: string;
  readonly partPath: string;
  private samplesName: string;
  private samplesAt: number;
  private fd: number = -1;

  constructor(directory: string, name: string) {
    this.name = name;
    this.prefix = directory + '/' + name;
    this.zipPath = this.prefix + '.zip';
    this.partPath = this.zipPath + '.part';
    this.samplesName = name + '.pk48';
    this.samplesAt = LOCAL_HEADER + utf8(this.samplesName).length;
  }

  begin(): number {
    try {
      clearLeftovers(this.prefix.substring(0, this.prefix.lastIndexOf('/')));
      const file = fs.openSync(this.partPath,
        fs.OpenMode.CREATE | fs.OpenMode.TRUNC | fs.OpenMode.READ_WRITE);
      this.fd = file.fd;
      fs.lseek(this.fd, this.samplesAt, fs.WhenceType.SEEK_SET);
      return this.fd;
    } catch (error) {
      this.drop();
      throw new Error(String(error));
    }
  }

  finish(logPath: string, header: string = ''): CaptureResult {
    if (this.fd < 0) {
      throw new Error('Capture zip is not open');
    }
    try {
      const meta = JSON.parse(fs.readTextSync(this.prefix + '.json')) as CaptureMetadata;
      const bytes = meta.pk48_bytes ?? 0;
      if (bytes <= 0 || bytes > MOST_BYTES) {
        throw new Error('Incomplete IQ capture');
      }
      const crc = (meta.pk48_crc32 ?? 0) >>> 0;
      const made = new Date();
      const times = dosTime(made);
      const time = times[0];
      const day = times[1];
      const entries: ZipEntry[] = [];
      const samples: ZipEntry = {
        name: this.samplesName,
        crc: crc,
        size: bytes,
        at: 0
      };
      entries.push(samples);
      const at = this.samplesAt + bytes;
      if (fs.statSync(this.fd).size < at) {
        throw new Error('Incomplete IQ capture');
      }
      fs.truncateSync(this.fd, at);

      const parts: ZipPart[] = [];
      const json = readBytes(this.prefix + '.json');
      parts.push({ name: this.name + '.json', data: json });
      if (fileExists(this.prefix + '.seq')) {
        parts.push({ name: this.name + '.seq', data: readBytes(this.prefix + '.seq') });
      }
      let log = header;
      try {
        log += fs.readTextSync(logPath);
      } catch (error) {
        engine.log('IQ log unavailable: ' + String(error));
      }
      parts.push({ name: this.name + '-log.txt', data: utf8(log) });

      fs.lseek(this.fd, 0, fs.WhenceType.SEEK_SET);
      writeAll(this.fd, headerBytes(samples, time, day, true));

      fs.lseek(this.fd, at, fs.WhenceType.SEEK_SET);
      for (const part of parts) {
        const entry: ZipEntry = {
          name: part.name,
          crc: crc32(part.data),
          size: part.data.byteLength,
          at: fs.lseek(this.fd, 0, fs.WhenceType.SEEK_CUR)
        };
        entries.push(entry);
        writeAll(this.fd, headerBytes(entry, time, day, true));
        writeAll(this.fd, part.data);
      }
      const indexAt = fs.lseek(this.fd, 0, fs.WhenceType.SEEK_CUR);
      for (const entry of entries) {
        writeAll(this.fd, headerBytes(entry, time, day, false));
      }
      const indexBytes = fs.lseek(this.fd, 0, fs.WhenceType.SEEK_CUR) - indexAt;
      const end = new ArrayBuffer(END_RECORD);
      const view = new DataView(end);
      view.setUint32(0, 0x06054B50, true);
      view.setUint16(4, 0, true);
      view.setUint16(6, 0, true);
      view.setUint16(8, entries.length, true);
      view.setUint16(10, entries.length, true);
      view.setUint32(12, indexBytes, true);
      view.setUint32(16, indexAt, true);
      view.setUint16(20, 0, true);
      writeAll(this.fd, new Uint8Array(end));
      fs.fsyncSync(this.fd);
      fs.closeSync(this.fd);
      this.fd = -1;
      fs.renameSync(this.partPath, this.zipPath);
      removeFile(this.prefix + '.json');
      removeFile(this.prefix + '.seq');
      return {
        name: this.name + '.zip',
        partial: meta.cut_short === true,
        leftOutPercent: leftOutPercent(meta)
      };
    } catch (error) {
      this.drop();
      engine.log('IQ archive failed: ' + String(error));
      throw new Error(String(error));
    }
  }

  drop(): void {
    if (this.fd >= 0) {
      try {
        fs.closeSync(this.fd);
      } catch (error) {
      }
      this.fd = -1;
    }
    removeFile(this.partPath);
    removeFile(this.prefix + '.json');
    removeFile(this.prefix + '.seq');
  }
}
