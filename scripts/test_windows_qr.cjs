// Run after building and staging the Windows web assets. Requires playwright-core and Chromium.
const assert = require('node:assert/strict');
const { spawn } = require('node:child_process');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { chromium } = require('playwright-core');

const project = path.resolve(__dirname, '..');
const hostDir = path.join(project, 'desktop/windows');
const go = process.env.RAAH_GO || 'go';
const size = { width: 368, height: 680 };
const subscriptionUrl = 'https://profiles.example.net/app/subscription?token=synthetic-qr-test';

function compileHarness(binary) {
  return new Promise((resolve, reject) => {
    const compile = spawn(go, ['test', '-c', '-o', binary, '.'], {
      cwd: hostDir,
      env: { ...process.env, GOCACHE: '/workspace/tools/go-cache' },
      stdio: 'inherit',
    });
    compile.on('error', reject);
    compile.on('exit', (code) => {
      if (code === 0) resolve();
      else reject(new Error(`Harness compilation failed (${code})`));
    });
  });
}

function harnessAddress(harness) {
  return new Promise((resolve, reject) => {
    const timeout = setTimeout(() => reject(new Error('Harness did not start')), 10_000);
    let out = '';
    harness.stdout.on('data', (chunk) => {
      out += chunk;
      const match = out.match(/RAAH_BROWSER_HARNESS_URL=(\S+)\n/);
      if (match) {
        clearTimeout(timeout);
        resolve(match[1]);
      }
    });
    harness.once('error', reject);
    harness.once('exit', (code) => {
      clearTimeout(timeout);
      reject(new Error(`Harness exited (${code})`));
    });
  });
}

async function showSemantics(page) {
  await page.locator('flutter-view').waitFor();
  await page.locator('flt-semantics-placeholder').dispatchEvent('click');
}

async function main() {
  const work = fs.mkdtempSync(path.join(os.tmpdir(), 'raah-compact-check-'));
  const binary = path.join(work, 'host-harness');
  const javascriptErrors = [];
  let browser;
  let harness;
  let page;
  try {
    fs.symlinkSync(path.join(hostDir, 'web'), path.join(work, 'web'), 'dir');
    await compileHarness(binary);
    harness = spawn(binary, ['-test.run=^TestHostBrowserHarness$'], {
      cwd: work,
      env: {
        ...process.env,
        RAAH_BROWSER_HARNESS: '1',
        RAAH_BROWSER_QR_IMAGES: ['qr_blank.png', 'qr_profile.png', 'qr_small_logo.png']
          .map(name => path.join(project, 'test/fixtures', name)).join(path.delimiter),
      },
      stdio: ['ignore', 'pipe', 'inherit'],
    });
    const address = await harnessAddress(harness);
    browser = await chromium.launch({
      executablePath: process.env.CHROME_EXECUTABLE || '/usr/bin/chromium',
      headless: true,
      args: ['--no-sandbox', '--disable-dev-shm-usage'],
      env: {
        ...process.env,
        XDG_CONFIG_HOME: '/workspace/tools/chromium-config',
        XDG_CACHE_HOME: '/workspace/tools/chromium-cache',
      },
    });
    page = await browser.newPage({ viewport: size, serviceWorkers: 'block' });
    page.on('pageerror', (e) => javascriptErrors.push(e.message));
    await page.addInitScript(() => {
      globalThis.fileInputCalls = 0;
      const click = HTMLInputElement.prototype.click;
      HTMLInputElement.prototype.click = function() {
        if (this.type === 'file') {
          globalThis.fileInputCalls++;
          return;
        }
        return click.call(this);
      };
    });
    const downloads = [];
    await page.route(`${address}api`, async route => {
      const request = route.request().postDataJSON();
      if (request.method !== 'fetchSubscription') return route.continue();
      if (request.args.url === 'https://www.cloudflare.com/cdn-cgi/trace') {
        return route.fulfill({ json: { result: { body: 'ip=192.0.2.42\n' } } });
      }
      assert.equal(request.args.url, subscriptionUrl);
      downloads.push(request.args.url);
      return route.fulfill({json:{result:{body:'trojan://example-password@vpn.example.net:443#QR%20subscription'}}});
    });
    await page.goto(address, {waitUntil:'networkidle'});
    await showSemantics(page);
    const readVault = () => page.evaluate(async () => {
      const response = JSON.parse(await globalThis.raahHostCall(JSON.stringify({method:'secureRead',args:{key:'raah.vault.v2'}})));
      return response.result ? JSON.parse(response.result) : null;
    });
    const submit = () => page.getByRole('button', {name:'Add profile', exact:true}).last().click();
    const pick = async (label = 'Import QR code') => {
      await page.mouse.move(80, 75);
      const control = page.locator('flt-semantics[role="button"]').filter({hasText:label}).first();
      const [response] = await Promise.all([
        page.waitForResponse(response => response.url() === `${address}api` &&
          response.request().postDataJSON()?.method === 'pickQrImage'),
        control.click(),
      ]);
      assert(response.ok());
      const reply = await response.json();
      assert.equal(reply.error, undefined);
      return reply.result;
    };
    const waitForPayload = async value => {
      await page.getByRole('button', {name:'Choose QR image', exact:true}).waitFor();
      await page.locator('flt-semantics textarea').first().click();
      const fields = await page.locator('textarea').evaluateAll(fields =>
        fields.map(field => ({tag: field.tagName, value: field.value})));
      assert(fields.some(field => field.value.includes(value)), JSON.stringify(fields));
    };
    assert.equal(await page.getByRole('button', {name:'Scan QR code', exact:true}).count(), 0);
    await pick();
    await page.getByText('No QR code was found in this image.', {exact:true}).first().waitFor();
    assert.equal(await page.getByRole('button', {name:'Choose QR image', exact:true}).count(), 0);
    await pick();
    await waitForPayload('example.com:443?security=tls');
    const initial = await readVault();
    assert.equal(initial?.profiles?.length ?? 0, 0);
    await submit();
    await page.getByRole('button', {name:'Choose QR image', exact:true}).waitFor({state:'hidden'});
    const vault = await readVault();
    assert.equal(vault.profiles.length, 1);
    assert.equal(vault.profiles[0].name, 'QR profile');
    assert.equal(vault.profiles[0].server, 'example.com');
    await page.getByRole('button', {name:'Add profile or subscription', exact:true}).click();
    await pick('Choose QR image');
    await waitForPayload(subscriptionUrl);
    assert.equal(downloads.length, 0);
    await submit();
    await page.getByRole('button', {name:'Choose QR image', exact:true}).waitFor({state:'hidden'});
    const next = await readVault();
    assert.equal(next.profiles.length, 2);
    assert.equal(next.subscriptions.length, 1);
    assert.equal(next.subscriptions[0].profileIds[0], next.profiles[1].id);
    assert.equal(downloads.length, 1);
    assert.equal(await pick(), null);
    await page.getByRole('button', {name:'Choose QR image', exact:true}).waitFor({state:'hidden'});
    assert.equal(await page.evaluate(() => globalThis.fileInputCalls), 0);
    assert.deepEqual(await readVault(), next);
    assert.deepEqual(javascriptErrors, []);
    console.log(JSON.stringify({nativePicker:true,qrProfile:true,qrSubscription:true,reviewBeforeSave:true,blankImageRejected:true,cancel:true,javascriptErrors}));
  } catch (error) {
    if (page) console.error(await page.locator('flt-semantics').evaluateAll((nodes) => nodes.map((e) => ({ label: e.getAttribute('aria-label'), role: e.getAttribute('role'), text: e.textContent })).filter((e) => e.label || e.text)));
    throw error;
  } finally {
    await browser?.close();
    if (harness && harness.exitCode === null) {
      const closed = new Promise((resolve) => harness.once('close', resolve));
      harness.kill();
      await closed;
    }
    fs.rmSync(work, { force: true, recursive: true });
  }
}

main().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});
