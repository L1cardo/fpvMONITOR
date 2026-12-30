import { ADAPTER_IDS, AdapterId } from '../generated/Upstream';

const EXTRA_ADAPTERS: AdapterId[] = [
  { vendor: 0x0411, product: 0x03d0 }
];

export const PORT_ADAPTER_IDS: AdapterId[] = ADAPTER_IDS.concat(EXTRA_ADAPTERS);
