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
    let downloads = 0;
    let tunnelState = {state:"disconnected"};
    let healthy = false;
    let connectError = null;
    const testedServers = [];
    await page.route(`${address}api`, async route => {
      const request = route.request().postDataJSON();
      if (request.method === 'probeLatency') {
        if (request.args.locate) return route.fulfill({json:{result:healthy
          ? {kind:'location',state:'ok',countryCode:'NL',ipAddress:'2001:db8::77'}
          : {kind:'location',state:'failed'}}});
        if (request.args.connected) return route.fulfill({json:{result: healthy ? {kind:'https',state:'ok',milliseconds:87} : {kind:'https',state:'failed',message:'Test fixture: HTTPS response unavailable.'}}});
        const config = JSON.parse(request.args.config);
        assert(config.dns && config.outbounds);
        testedServers.push(config.outbounds[0].server);
        return route.fulfill({json:{result:{kind:'https',state:'ok',milliseconds:123}}});
      }
      if (request.method === 'connect' && connectError) return route.fulfill({json:{error:connectError}});
      if (request.method === 'connect') {tunnelState={state:'connected',startedAt:Date.now()};return route.fulfill({json:{result:tunnelState}});}
      if (request.method === 'disconnect') {tunnelState={state:'disconnected'};return route.fulfill({json:{result:tunnelState}});}
      if (request.method === 'status') return route.fulfill({json:{result:tunnelState}});
      if (request.method !== 'fetchSubscription') return route.continue();
      if (request.args.url === 'https://www.cloudflare.com/cdn-cgi/trace') {
        return route.fulfill({ json: { result: { body: 'ip=192.0.2.42\n' } } });
      }
      assert.equal(request.args.url, 'https://example.com/sub/test');
      downloads++;
      const payload = Buffer.from('vless://11111111-1111-4111-8111-111111111111@one.example:443?security=tls&headerType=none#One\n' +
        'trojan://fixture@two.example:443#Two').toString('base64');
      await route.fulfill({json: {result: payload}});
    });
    await page.goto(address, {waitUntil:'networkidle'});
    await showSemantics(page);
    await page.getByText('Public IP  192.0.2.42', {exact:true}).waitFor();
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
    assert.equal(downloads,1);
    assert.equal(vault.subscriptions.length,1);
    assert.equal(vault.profiles.length,2);
    assert.equal(vault.subscriptions[0].name,'Browser subscription');
    assert(vault.subscriptions[0].id.startsWith('s'));
    assert.equal(new Set(vault.subscriptions[0].profileIds).size,2);
    await page.reload({waitUntil:'networkidle'});
    await showSemantics(page);
    assert.deepEqual(await readVault(), vault);
    await page.getByRole('button',{name:/Choose server/}).first().click();
    await page.getByRole('button',{name:'Test',exact:true}).first().click();
    await page.getByText('123 ms',{exact:true}).first().waitFor();
    await page.getByRole('button',{name:'Test all',exact:true}).click();
    await page.waitForFunction(() => Array.from(document.querySelectorAll('flt-semantics')).filter(e=>e.textContent==='123 ms').length>=2);
    assert(testedServers.includes('one.example') && testedServers.includes('two.example'));
    assert.equal(tunnelState.state,'disconnected');
    await page.screenshot({path:path.join(project,'dist/real-delay-list.png')});
    await page.getByRole('button',{name:'One',exact:true}).click();
    await page.setViewportSize({width:368,height:252});
    await page.getByRole('button',{name:'Connect',exact:true}).click();
    await page.getByText('HTTPS failed',{exact:true}).waitFor();
    assert(await page.getByRole('button',{name:'Disconnect',exact:true}).count());
    await page.setViewportSize({width:368,height:336});
    await page.getByText('Test fixture: HTTPS response unavailable.',{exact:true}).waitFor();
    await page.screenshot({path:path.join(project,'dist/real-delay-failed.png')});
    await page.setViewportSize({width:368,height:252});
    const exitFlag = page.waitForResponse(response => response.ok() && response.url().endsWith('/assets/assets/flags/nl.png'));
    healthy=true;
    await page.getByRole('button',{name:'HTTPS failed',exact:true}).click();
    await page.getByText('87 ms',{exact:true}).waitFor();
    assert(await page.getByRole('button',{name:'Disconnect',exact:true}).count());
    await page.waitForFunction(() => Array.from(document.querySelectorAll('flt-semantics')).some(
      node => (node.textContent || '').includes('Netherlands. VPN exit country.') ||
        (node.getAttribute('aria-label') || '').includes('Netherlands. VPN exit country.'),
    ));
    await exitFlag;
    await page.getByText('VPN IP  2001:db8::77', {exact:true}).waitFor();
    assert.equal(await page.getByText('Public IP  192.0.2.42', {exact:true}).count(),0);
    await page.mouse.move(360, 245);
    await page.waitForTimeout(250);
    await page.screenshot({path:path.join(project,'dist/real-delay-connected.png')});
    await page.getByRole('button',{name:'Disconnect',exact:true}).click();
    await page.getByRole('button',{name:'Connect',exact:true}).waitFor();
    await page.getByText('Public IP  192.0.2.42', {exact:true}).waitFor();
    assert.equal(await page.getByText('VPN IP  2001:db8::77',{exact:true}).count(),0);
    assert.equal(await page.getByText('87 ms',{exact:true}).count(),0);
    connectError = {code:'RUNTIME_ERROR',message:'Could not securely manage the VPN engine process.'};
    await page.getByRole('button',{name:'Connect',exact:true}).click();
    await page.getByText(connectError.message,{exact:true}).waitFor({timeout:5000});
    await page.screenshot({path:path.join(project,'dist/windows-connection-error.png')});
    for (const diagnostic of [
      {code:'RUNTIME_ERROR',message:'The VPN engine stopped. (Engine exit code 1.)'},
      {code:'TIMEOUT',message:'The native VPN runtime did not respond in time.'},
    ]) {
      connectError = diagnostic;
      await page.getByRole('button',{name:'Connect',exact:true}).click();
      await page.getByText(diagnostic.message,{exact:true}).waitFor({timeout:5000});
    }

    assert.equal(await page.getByText('The Windows operation failed. Check the engine and system permissions.',{exact:true}).count(),0);
    assert.deepEqual(javascriptErrors,[]);
    console.log(JSON.stringify({subscriptionImport:true,profiles:2,realDelayList:true,failedThenSuccessfulConnectionCheck:true,noStaleDelay:true,connectionDiagnostics:true,downloads,javascriptErrors}));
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
