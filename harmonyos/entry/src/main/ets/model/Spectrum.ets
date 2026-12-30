import { DJI_PLANS, WIDE_MHZ, SAME_CHANNEL_MHZ } from '../generated/Upstream';
import { Channel, channelsOf, hdzChannels, spectrumSpan } from './Channels';
import { SpectrumData, SpectrumSignal } from './RadioStatus';

export const SYSTEMS: Resource[] = [$r('app.string.fpv_system_analog'), $r('app.string.fpv_system_dji'), $r('app.string.fpv_system_hdzero')];
export function spanFor(system: number, band: string): number[] {
  return spectrumSpan(system === 1 ? 'R' : band);
}

export function markers(system: number, band: string, model: number, data: SpectrumData): Channel[] {
  if (system === 0) return channelsOf(band);
  if (system === 2) return hdzChannels(band);
  const plan = DJI_PLANS[model];
  return plan.filter(marker => {
    const twin = plan.find(other => other.wide !== marker.wide && Math.abs(other.mhz - marker.mhz) < 1);
    if (!twin) return true;
    const wide = data.carriers.some(c => c.width >= WIDE_MHZ && Math.abs(c.mhz - marker.mhz) < SAME_CHANNEL_MHZ);
    return marker.wide === wide;
  }).map((marker, i: number): Channel => {
    return { name: marker.name, number: i + 1, mhz: marker.mhz, band: 'DJI' };
  });
}

export function djiMarker(model: number, mhz: number, width: number): string {
  const marker = DJI_PLANS[model].find(point =>
    point.wide === (width >= WIDE_MHZ) && Math.abs(point.mhz - mhz) < SAME_CHANNEL_MHZ);
  return marker?.name ?? '';
}

export function wifiSignals(data: SpectrumData, span: number[]): SpectrumSignal[] {
  return data.signals.filter((signal: SpectrumSignal) =>
    signal.kind.toLowerCase() === 'wifi' && signal.hiMhz > span[0] && signal.loMhz < span[1]);
}

export function drawSpectrum(ctx: CanvasRenderingContext2D, data: SpectrumData, system: number,
  band: string, model: number, chosen: number, message: string): void {
  const w = ctx.width;
  const points = markers(system, band, model, data).sort((a: Channel, b: Channel) => a.mhz - b.mhz);
  const span = spanFor(system, band);
  const xAt = (mhz: number): number => w * (mhz - span[0]) / (span[1] - span[0]);
  ctx.font = '11vp sans-serif';
  const rows: number[] = [];
  let right = -100;
  for (const point of points) {
    const half = Math.max(13, ctx.measureText(point.name).width / 2);
    const row = xAt(point.mhz) - half < right + 4 ? 1 : 0;
    if (row === 0) right = xAt(point.mhz) + half;
    rows.push(row);
  }
  const extra = rows.includes(1) ? 17 : 0;
  const h = ctx.height - 43 - extra;
  if (w <= 0 || h <= 0) return;
  ctx.clearRect(0, 0, w, ctx.height);
  ctx.fillStyle = '#282A2E';
  ctx.fillRect(0, 0, w, h);
  ctx.font = '11vp sans-serif';
  ctx.textAlign = 'center';
  for (let i = 0; i < points.length; i++) {
    const point = points[i];
    const labelY = h + 13 + rows[i] * 17;
    const x = xAt(point.mhz);
    const selected = system === 0 && chosen === point.mhz;
    const live = data.carriers.some(c => Math.abs(c.mhz - point.mhz) < SAME_CHANNEL_MHZ);
    ctx.fillStyle = live ? '#553DDCB4' : '#12FFFFFF';
    ctx.fillRect(x, 0, 1, h);
    if (selected) {
      ctx.fillStyle = '#EEEEEE';
      ctx.beginPath();
      ctx.arc(x - 5, labelY, 8, Math.PI / 2, 1.5 * Math.PI);
      ctx.arc(x + 5, labelY, 8, -Math.PI / 2, Math.PI / 2);
      ctx.fill();
    }
    ctx.fillStyle = selected ? '#101216' : live ? '#3DDCB4' : '#B3FFFFFF';
    ctx.fillText(point.name, x, labelY + 4);
  }
  ctx.fillStyle = '#99FFFFFF';
  ctx.font = '10vp sans-serif';
  for (let mhz = Math.ceil(span[0] / 50) * 50; mhz <= span[1] - 10; mhz += 50) {
    ctx.fillText(mhz.toString(), xAt(mhz), h + extra + 37);
  }
  for (const value of [10, 20, 30]) {
    const y = h - 22 - value * (h - 34) / 42;
    ctx.fillStyle = '#0BFFFFFF';
    ctx.fillRect(0, y, w, 0.5);
    ctx.fillStyle = '#99FFFFFF';
    ctx.fillText(value + ' dB', w - 23, y - 4);
  }
  if (data.empty) {
    ctx.fillStyle = '#C2FFFFFF';
    ctx.font = '13.5vp sans-serif';
    ctx.fillText(message, w / 2, h / 2 + 5);
    return;
  }
  const bins = data.db.filter((v: number) => Number.isFinite(v)).sort((a: number, b: number) => a - b);
  const floor = bins[Math.floor(bins.length * 0.2)];
  const peak = Math.max(42, bins[bins.length - 1] - floor + 4);
  if (data.atMhz > 0) {
    ctx.fillStyle = '#12FFFFFF';
    ctx.fillRect(xAt(data.atMhz - data.atWidthMhz / 2), 0, xAt(span[0] + data.atWidthMhz), h);
  }
  const wifi = wifiSignals(data, span);
  for (const signal of wifi) {
    const left = xAt(signal.loMhz);
    const right = xAt(signal.hiMhz);
    ctx.fillStyle = signal.active ? '#2496A0FF' : '#1296A0FF';
    ctx.fillRect(left, 0, right - left, h);
    ctx.fillStyle = signal.active ? '#9696A0FF' : '#6696A0FF';
    ctx.fillRect(left, 0, 1.2, h);
    ctx.fillRect(right - 1.2, 0, 1.2, h);
    ctx.fillStyle = '#C7CCFF';
    ctx.fillText(signal.label, Math.max(32, Math.min(w - 32, (left + right) / 2)), 18);
  }
  if (wifi.length === 0) {
    for (const c of data.carriers) {
      if (c.kind.toLowerCase() === 'wifi') {
        ctx.fillStyle = '#2296A0FF';
        ctx.fillRect(xAt(c.mhz - c.width / 2), 0, xAt(span[0] + c.width), h);
        ctx.fillStyle = '#B4BAFF';
        ctx.fillText('Wi-Fi ' + Math.round((c.mhz - 5000) / 5), xAt(c.mhz), 18);
      }
    }
  }
  ctx.strokeStyle = '#3DDCB4';
  ctx.lineWidth = 1.5;
  ctx.beginPath();
  let connected = false;
  for (let i = 0; i < data.db.length; i++) {
    if (!Number.isFinite(data.db[i])) {
      connected = false;
      continue;
    }
    const x = xAt(data.firstMhz + i * data.binMhz);
    const y = Math.min(h, h - 22 - (data.db[i] - floor) * (h - 34) / peak);
    if (connected) ctx.lineTo(x, y);
    else ctx.moveTo(x, y);
    connected = true;
  }
  ctx.stroke();
}
