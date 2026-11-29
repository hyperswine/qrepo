const assert = require('node:assert/strict');
const {spawn} = require('node:child_process');
const {mkdtempSync, rmSync} = require('node:fs');
const {tmpdir} = require('node:os');
const {join} = require('node:path');
const {chromium} = require('playwright');

async function main() {
  const executable = process.argv[2];
  assert(executable, 'usage: node swiftui/example/test_web.cjs COUNTER_WEB');
  const scratch = mkdtempSync(join(tmpdir(), 'fpr-counter-'));
  const server = spawn(executable, [join(scratch, 'counter.kvlog')], {stdio: ['ignore', 'pipe', 'inherit']});
  try {
    const port = await new Promise((resolve, reject) => {
      let output = '';
      const timer = setTimeout(() => reject(new Error('Counter server startup timed out')), 10000);
      server.stdout.on('data', chunk => {
        output += chunk;
        const match = output.match(/ready (\d+)\r?\n/);
        if (!match) return;
        clearTimeout(timer);
        resolve(Number(match[1]));
      });
      server.once('error', error => { clearTimeout(timer); reject(error); });
      server.once('exit', status => { clearTimeout(timer); reject(new Error('Counter server exited: ' + status)); });
    });
    const browser = await chromium.launch({headless: true, executablePath: process.env.CHROME_BIN});
    try {
      const page = await browser.newPage();
      page.setDefaultTimeout(8000);
      await page.goto('http://127.0.0.1:' + port);
      const root = page.locator('[data-lv-key=counter]');
      const row = root.locator('[data-lv-key=actions]');
      assert.deepEqual(await root.evaluate(node => {
        const style = getComputedStyle(node);
        return [style.flexDirection, style.gap, style.padding];
      }), ['column', '12px', '16px']);
      assert.deepEqual(await row.evaluate(node => {
        const style = getComputedStyle(node);
        return [style.flexDirection, style.gap];
      }), ['row', '8px']);
      const add = row.getByRole('button', {name: 'Add One'});
      const reset = row.getByRole('button', {name: 'Reset'});
      assert.equal(await add.getAttribute('data-lv-key'), 'increment');
      assert.equal(await reset.getAttribute('data-lv-key'), 'reset');
      assert.equal(await reset.isEnabled(), false);
      await add.evaluate(node => { window.originalAdd = node; });
      await add.click();
      await root.getByText('Count: 1', {exact: true}).waitFor();
      assert(await add.evaluate(node => node === window.originalAdd));
      assert.equal(await reset.isEnabled(), true);
      await reset.click();
      await root.getByText('Count: 0', {exact: true}).waitFor();
      assert.equal(await reset.isEnabled(), false);
      console.log('FP-RISC browser counter rendered and handled keyed actions: PASS');
    } finally {
      await browser.close();
    }
  } finally {
    if (server.exitCode === null && server.signalCode === null && server.pid != null) {
      const stopped = new Promise(resolve => { server.once('exit', resolve); });
      server.kill();
      await stopped;
    }
    rmSync(scratch, {recursive: true, force: true});
  }
}

main().catch(error => { console.error(error); process.exitCode = 1; });
