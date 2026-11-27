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
      env: { ...process.env, RAAH_BROWSER_HARNESS: '1' },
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
    const downloads = [];
    let updateSecond = false;
    await page.route(`${address}api`, async route => {
      const request = route.request().postDataJSON();
      if (request.method !== 'fetchSubscription') return route.continue();
      if (request.args.url === 'https://www.cloudflare.com/cdn-cgi/trace') {
        return route.fulfill({ json: { result: { body: 'ip=192.0.2.42\n' } } });
      }
      const url = request.args.url;
      assert(['https://example.com/sub/test', 'https://example.com/sub/second'].includes(url));
      downloads.push(url);
      if (url.endsWith('/second')) {
        const body = '# Provider note\nunsupported-fixture://invalid.example\n' +
          (updateSecond ? 'trojan://new@updated.example:443#Third' : 'trojan://initial@three.example:443#Third');
        return route.fulfill({json:{result:{body,userInfo:`upload=0; download=${updateSecond ? 3072 : 1024}; total=4096`}}});
      }
      const body = Buffer.from('vless://11111111-1111-4111-8111-111111111111@one.example:443?security=tls&headerType=none#One\n' +
        'trojan://fixture@two.example:443#Two').toString('base64');
      await route.fulfill({json:{result:{body,userInfo:'upload=0; download=2048; total=4096'}}});
    });
    await page.goto(address, {waitUntil:'networkidle'});
    await showSemantics(page);
    await page.getByRole('button', {name: 'Add profile', exact:true}).first().click();
    await page.getByRole('textbox', {name:'Profile name (optional)',exact:true}).click();
    await page.waitForTimeout(200);
    await page.keyboard.insertText('Browser subscription');
    await page.locator('flt-semantics textarea').first().click();
    await page.waitForTimeout(200);
    await page.keyboard.insertText('https://example.com/sub/test#Provider');
    await page.waitForTimeout(200);
    await page.getByRole('button', {name:'Add profile',exact:true}).last().click();
    await page.waitForFunction(() => document.body.textContent.includes('RangeError') || !document.querySelector('[role=dialog]'));
    const errors = await page.getByText(/RangeError/).allTextContents();
    assert.deepEqual(errors, [], 'Subscription import must not throw a JavaScript integer error');
    const readVault = () => page.evaluate(async () => {
      const response = JSON.parse(await globalThis.raahHostCall(JSON.stringify({method:'secureRead',args:{key:'raah.vault.v2'}})));
      return response.result ? JSON.parse(response.result) : null;
    });
    const vault = await readVault();
    assert(vault, 'Subscription import did not save the vault');
    assert.equal(downloads.length,1);
    assert.equal(vault.subscriptions.length,1);
    assert.equal(vault.profiles.length,2);
    assert.equal(vault.subscriptions[0].name,'Browser subscription');
    assert(vault.subscriptions[0].id.startsWith('s'));
    assert.equal(new Set(vault.subscriptions[0].profileIds).size,2);
    await page.getByRole('button',{name:'Menu',exact:true}).click();
    await page.getByRole('menuitem',{name:'Subscriptions',exact:true}).click();
    await page.getByRole('button',{name:'Add subscription',exact:true}).click();
    await page.getByRole('textbox',{name:'Subscription HTTPS URL',exact:true}).click();
    await page.keyboard.insertText('https://example.com/sub/second#Second%20provider');
    await page.getByRole('button',{name:'Save',exact:true}).click();
    await page.getByText('Second provider',{exact:true}).waitFor();
    await page.getByRole('button',{name:'Back to connection',exact:true}).click();
    await page.getByRole('button',{name:/Choose server/}).first().click();
    await page.getByRole('button',{name:'Third',exact:true}).click();
    updateSecond = true;
    await page.getByRole('button',{name:'Refresh selected subscription',exact:true}).click();
    await page.getByText('Subscription refreshed.',{exact:true}).first().waitFor();
    const updated = await readVault();
    assert.deepEqual(downloads,['https://example.com/sub/test','https://example.com/sub/second','https://example.com/sub/second']);
    assert.equal(updated.subscriptions.length,2);
    assert.deepEqual(updated.subscriptions[0],vault.subscriptions[0]);
    assert.equal(updated.subscriptions[1].usage.usedBytes,3072);
    assert(updated.profiles.some(profile => profile.server === 'updated.example'));
    assert.equal(updated.profiles.length,3);
    await page.reload({waitUntil:'networkidle'});
    await showSemantics(page);
    assert.deepEqual(await readVault(),updated);
    assert.deepEqual(javascriptErrors,[]);
    console.log(JSON.stringify({subscriptionImport:true,subscriptions:2,profiles:3,selectedOnly:true,quotaUpdated:true,persistedAfterReload:true,downloads,javascriptErrors}));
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
