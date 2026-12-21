import { BANDS, HDZ_L, HDZ_R, SAME_CHANNEL_MHZ, LOW_SPAN, MAIN_SPAN } from '../generated/Upstream';

export interface Channel {
  band: string;
  number: number;
  mhz: number;
  name: string;
}

export function channelsOf(band: string): Channel[] {
  const freqs: number[] = BANDS.find(item => item.code === band)?.frequencies ?? [];
  const out: Channel[] = [];
  for (let i = 0; i < freqs.length; i++) {
    out.push({
      band: band,
      number: i + 1,
      mhz: freqs[i],
      name: band + (i + 1).toString()
    });
  }
  return out;
}

export function bandIndex(band: string): number {
  for (let i = 0; i < BANDS.length; i++) {
    if (BANDS[i].code === band) {
      return i;
    }
  }
  return 0;
}

export function bandTitle(band: string): string {
  return BANDS[bandIndex(band)].title;
}

export function hdzChannels(band: string): Channel[] {
  const names = band === 'L' ? HDZ_L : HDZ_R;
  return names.map((name: string): Channel => channelsOf(name[0])[Number(name.substring(1)) - 1]);
}

export function hdzChannelAt(mhz: number, within: number = SAME_CHANNEL_MHZ): Channel | null {
  let nearest: Channel | null = null;
  for (const channel of hdzChannels('R').concat(hdzChannels('L'))) {
    const distance = Math.abs(channel.mhz - mhz);
    if (distance < within) {
      nearest = channel;
      within = distance;
    }
  }
  return nearest;
}

export function nearestChannel(mhz: number, preferBand: string, maxOff: number = 6.0): Channel | null {
  let best: Channel | null = null;
  let bestOff: number = maxOff;
  const order: string[] = [preferBand];
  for (let i = 0; i < BANDS.length; i++) {
    if (BANDS[i].code !== preferBand) {
      order.push(BANDS[i].code);
    }
  }
  for (let b = 0; b < order.length; b++) {
    const list: Channel[] = channelsOf(order[b]);
    for (let i = 0; i < list.length; i++) {
      const off: number = Math.abs(list[i].mhz - mhz);
      if (off < bestOff - 0.01) {
        bestOff = off;
        best = list[i];
      }
    }
  }
  return best;
}

export function channelAt(mhz: number, preferBand: string): Channel | null {
  return nearestChannel(mhz, preferBand, SAME_CHANNEL_MHZ);
}

export function channelLabel(mhz: number, preferBand: string): string {
  if (mhz <= 0) {
    return '';
  }
  const channel: Channel | null = channelAt(mhz, preferBand);
  return channel !== null ? channel.name : Math.round(mhz).toString();
}

export function spectrumSpan(band: string): number[] {
  return band === 'L' ? LOW_SPAN : MAIN_SPAN;
}
