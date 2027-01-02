import { spawn, ChildProcess } from 'node:child_process';
import { closeSync, mkdirSync, mkdtempSync, openSync, readFileSync, rmSync, existsSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';

/** Resolves true when [child] exits within [ms] (clearing the timer either way). */
function waitForExit(child: ChildProcess, ms: number): Promise<boolean> {
  if (child.exitCode !== null || child.signalCode !== null) return Promise.resolve(true);
  return new Promise((done) => {
    const onExit = (): void => {
      clearTimeout(timer);
      done(true);
    };
    const timer = setTimeout(() => {
      child.off('exit', onExit);
      done(false);
    }, ms);
    timer.unref();
    child.once('exit', onExit);
  });
}

/**
 * Starts a test Hub for the run: fresh data dir, deterministic fake
 * providers, demo household, auto-approved pairing, serving the web build.
 * Skipped when DEARTH_E2E_URL points at an already running Hub.
 */
export default async function globalSetup(): Promise<() => Promise<void>> {
  if (process.env.DEARTH_E2E_URL) return async () => {};
  const root = resolve(__dirname, '..');
  const web = join(root, 'apps/dearth_app/build/web');
  if (!existsSync(join(web, 'index.html'))) {
    throw new Error(`No web build at ${web}. Run tool/e2e.sh (it builds first) or tool/build_web.sh.`);
  }
  const port = Number(process.env.DEARTH_E2E_PORT ?? 18400);
  const adminPassword = process.env.DEARTH_E2E_ADMIN_PASSWORD ?? 'e2e-admin';
  process.env.DEARTH_E2E_ADMIN_PASSWORD = adminPassword;
  const data = mkdtempSync(join(tmpdir(), 'dearth-e2e-'));
  // Where a journey puts pictures for a "folder on the Hub" (workers inherit it).
  const photos = join(data, 'pictures');
  mkdirSync(photos);
  process.env.DEARTH_E2E_PHOTOS = photos;
  const env = {
    ...process.env,
    DEARTH_DATA_DIR: data,
    DEARTH_PORT: String(port),
    DEARTH_HOST: '127.0.0.1',
    DEARTH_FAKE_PROVIDERS: '1',
    DEARTH_SEED_DEMO: '1',
    DEARTH_AUTO_APPROVE: '1',
    DEARTH_ADMIN_PASSWORD: adminPassword,
    DEARTH_WEB_DIR: web,
    DEARTH_PHOTO_DIRS: photos,
    // The test runner waits for the Hub's own "listening on" info log line
    // before trusting /api/health, so info logging must stay enabled.
    DEARTH_LOG_LEVEL: 'info',
    TZ: 'America/Denver',
  };
  const bin = process.env.DEARTH_HUB_BIN;
  // Capture the Hub's own output and require its "listening on" line plus a
  // live PID, so a stale Hub already answering /api/health on the same port
  // can never be mistaken for the one this run started.
  const logPath = join(data, 'hub.log');
  const logFd = openSync(logPath, 'w');
  const hub: ChildProcess = bin
    ? spawn(bin, ['serve'], { env, stdio: ['ignore', logFd, logFd] })
    : spawn('dart', ['run', 'bin/dearth_hub.dart', 'serve'], { cwd: join(root, 'hub/dearth_hub'), env, stdio: ['ignore', logFd, logFd] });
  closeSync(logFd);
  const logText = (): string => {
    try {
      return readFileSync(logPath, 'utf8');
    } catch {
      return '';
    }
  };

  const deadline = Date.now() + 120_000;
  let listening = false;
  for (;;) {
    if (hub.exitCode !== null) {
      throw new Error(`Test Hub exited early with code ${hub.exitCode}\n${logText().slice(-4000)}`);
    }
    if (!listening && logText().includes(`listening on http://127.0.0.1:${port}`)) listening = true;
    if (listening) {
      try {
        const res = await fetch(`http://127.0.0.1:${port}/api/health`);
        if (res.ok) break;
      } catch {
        // not up yet
      }
    }
    if (Date.now() > deadline) throw new Error(`Test Hub did not start within 120 s\n${logText().slice(-4000)}`);
    await new Promise((r) => setTimeout(r, 500));
  }
  return async () => {
    if (hub.exitCode === null && hub.signalCode === null) {
      hub.kill('SIGTERM');
      if (!(await waitForExit(hub, 5_000))) {
        hub.kill('SIGKILL');
        await waitForExit(hub, 2_000);
      }
    }
    rmSync(data, { recursive: true, force: true });
  };
}
