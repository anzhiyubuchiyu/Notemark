import { createWorkerTransport } from './worker.mjs';

createWorkerTransport(process.stdin, process.stdout, {
  exitOnStdinClose: true,
});
