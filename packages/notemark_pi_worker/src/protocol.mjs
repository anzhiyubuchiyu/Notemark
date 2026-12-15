export const PROTOCOL_VERSION = 1;

export function encodeFrame(frame) {
  return `${JSON.stringify({ version: PROTOCOL_VERSION, ...frame })}\n`;
}

export function decodeFrame(line) {
  const value = JSON.parse(line);
  if (!value || value.version !== PROTOCOL_VERSION || typeof value.type !== 'string') {
    throw new Error('Invalid Notemark Pi IPC frame');
  }
  return value;
}
