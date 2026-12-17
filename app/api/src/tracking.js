import { randomInt } from 'node:crypto';

// Tracking number: "LG" followed by 10 characters, without ambiguous ones (0/O, 1/I).
const ALPHABET = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
export const TRACKING_NUMBER_PATTERN = '^LG[A-Z0-9]{10}$';

export function newTrackingNumber() {
  let suffix = '';
  for (let i = 0; i < 10; i += 1) suffix += ALPHABET[randomInt(ALPHABET.length)];
  return `LG${suffix}`;
}

export const PARCEL_STATUSES = ['created', 'in_transit', 'out_for_delivery', 'delivered', 'returned'];
