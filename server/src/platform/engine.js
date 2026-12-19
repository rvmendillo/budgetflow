import { spawn } from 'node:child_process';

/**
 * Runs the Swift engine binary (Core target `bfengine`): one JSON request on stdin, one JSON reply on stdout.
 * A small pool caps concurrent processes; each run has a timeout and a stdout cap.
 */
export function createEngine(binaryPath, { concurrency = 2, timeoutMs = 20_000, maxOutput = 8_000_000 } = {}) {
  let running = 0;
  const queue = [];
  const next = () => { if (running < concurrency && queue.length) queue.shift()(); };

  function runOnce(request) {
    return new Promise((resolve, reject) => {
      const child = spawn(binaryPath, [], { stdio: ['pipe', 'pipe', 'pipe'] });
      const out = [];
      let size = 0, err = '';
      const timer = setTimeout(() => { child.kill('SIGKILL'); reject(Object.assign(new Error('Engine timed out.'), { status: 504, code: 'engine_timeout' })); }, timeoutMs);
      child.stdout.on('data', (d) => { size += d.length; if (size > maxOutput) child.kill('SIGKILL'); else out.push(d); });
      child.stderr.on('data', (d) => { err += d.toString().slice(0, 2000); });
      child.on('error', (e) => { clearTimeout(timer); reject(Object.assign(new Error(`Engine unavailable: ${e.code || e.message}`), { status: 503, code: 'engine_unavailable' })); });
      child.on('close', (code) => {
        clearTimeout(timer);
        let json;
        try { json = JSON.parse(Buffer.concat(out).toString('utf8')); } catch { json = null; }
        if (json?.error) return reject(Object.assign(new Error(json.error.message || 'Engine error.'), { status: 422, code: json.error.code || 'engine_error' }));
        if (code !== 0 || !json) return reject(Object.assign(new Error('Engine failed.'), { status: 500, code: 'engine_failed', detail: err }));
        resolve(json);
      });
      child.stdin.end(JSON.stringify(request));
    });
  }

  return {
    run(request) {
      return new Promise((resolve, reject) => {
        queue.push(() => { running++; runOnce(request).then(resolve, reject).finally(() => { running--; next(); }); });
        next();
      });
    },
  };
}
