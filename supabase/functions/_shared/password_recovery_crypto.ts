// Shared Web Crypto helpers for household password recovery.
// Uses PBKDF2-SHA256 (100,000 iterations), constant-time hex comparison,
// and rejection-sampled CSPRNG 6-digit reset codes.

export const PBKDF2_ITERATIONS = 100_000;
export const SECURITY_QUESTION_1 = "What is your favourite car?";
export const SECURITY_QUESTION_2 = "What is your favourite food?";

const textEncoder = new TextEncoder();

export function normalizeSecurityAnswer(input: string): string {
  return input.trim().toLowerCase().replace(/\s+/g, " ");
}

export function validateSecurityAnswer(
  raw: unknown,
  label: string,
):
  | { ok: true; value: string; normalized: string }
  | { ok: false; error: string } {
  if (typeof raw !== "string") {
    return { ok: false, error: `${label} is required` };
  }
  const trimmed = raw.trim();
  if (trimmed.length < 2 || trimmed.length > 100) {
    return {
      ok: false,
      error: `${label} must be between 2 and 100 characters`,
    };
  }
  const normalized = normalizeSecurityAnswer(trimmed);
  if (normalized.length < 2) {
    return {
      ok: false,
      error: `${label} must contain at least 2 non-space characters`,
    };
  }
  return { ok: true, value: trimmed, normalized };
}

export function bytesToHex(bytes: Uint8Array): string {
  let hex = "";
  for (let i = 0; i < bytes.length; i++) {
    hex += bytes[i].toString(16).padStart(2, "0");
  }
  return hex;
}

export function hexToBytes(hex: string): Uint8Array | null {
  const clean = hex.trim().toLowerCase();
  if (clean.length === 0 || clean.length % 2 !== 0 || !/^[0-9a-f]+$/.test(clean)) {
    return null;
  }
  const out = new Uint8Array(clean.length / 2);
  for (let i = 0; i < out.length; i++) {
    out[i] = parseInt(clean.slice(i * 2, i * 2 + 2), 16);
  }
  return out;
}

export function generateSaltHex(byteLength = 16): string {
  const bytes = new Uint8Array(byteLength);
  crypto.getRandomValues(bytes);
  return bytesToHex(bytes);
}

export async function hashSecret(
  normalizedValue: string,
  saltHex: string,
): Promise<string> {
  const saltBytes = hexToBytes(saltHex);
  if (!saltBytes || saltBytes.length < 8) {
    throw new Error("Invalid salt hex provided to hashSecret");
  }

  const keyMaterial = await crypto.subtle.importKey(
    "raw",
    textEncoder.encode(normalizedValue),
    "PBKDF2",
    false,
    ["deriveBits"],
  );

  const derivedBits = await crypto.subtle.deriveBits(
    {
      name: "PBKDF2",
      salt: saltBytes.buffer as ArrayBuffer,
      iterations: PBKDF2_ITERATIONS,
      hash: "SHA-256",
    },
    keyMaterial,
    256,
  );

  return bytesToHex(new Uint8Array(derivedBits));
}

export function constantTimeEqualHex(aHex: string, bHex: string): boolean {
  const aBytes = hexToBytes(aHex);
  const bBytes = hexToBytes(bHex);
  if (!aBytes || !bBytes) {
    return false;
  }

  const maxLen = Math.max(aBytes.length, bBytes.length);
  let diff = aBytes.length ^ bBytes.length;
  for (let i = 0; i < maxLen; i++) {
    const av = i < aBytes.length ? aBytes[i] : 0;
    const bv = i < bBytes.length ? bBytes[i] : 0;
    diff |= av ^ bv;
  }
  return diff === 0;
}

export async function verifySecret(
  normalizedValue: string,
  saltHex: string,
  expectedHashHex: string,
): Promise<boolean> {
  if (!saltHex || !expectedHashHex) {
    return false;
  }
  try {
    const computedHex = await hashSecret(normalizedValue, saltHex);
    return constantTimeEqualHex(computedHex, expectedHashHex);
  } catch {
    return false;
  }
}

export function generateSixDigitResetCode(): string {
  const min = 100_000;
  const range = 900_000;
  const maxValid = Math.floor(0x1_0000_0000 / range) * range;
  const buf = new Uint32Array(1);

  while (true) {
    crypto.getRandomValues(buf);
    const val = buf[0];
    if (val < maxValid) {
      return String(min + (val % range));
    }
  }
}
