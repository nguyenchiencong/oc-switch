const test = require('node:test');
const assert = require('node:assert');
const fs = require('node:fs');
const path = require('node:path');
const { spawnSync } = require('node:child_process');
const os = require('node:os');

const cliPath = path.resolve(__dirname, '../bin/oc-switch.js');

function runCLI(args, env) {
  return spawnSync('node', [cliPath, ...args], { env, encoding: 'utf8', windowsHide: true });
}

test('oc-switch CLI End-to-End', async (t) => {
  // Setup temporary isolated OS environment
  const tempDir = fs.mkdtempSync(path.join(os.tmpdir(), 'oc-switch-test-'));
  const opencodeDir = path.join(tempDir, '.local', 'share', 'opencode');
  const authPath = path.join(opencodeDir, 'auth.json');
  const accountsDir = path.join(opencodeDir, 'accounts');
  const currentPath = path.join(opencodeDir, 'current_profile.txt');

  const testEnv = {
    ...process.env,
    HOME: tempDir,
    USERPROFILE: tempDir,
  };

  t.after(() => {
    fs.rmSync(tempDir, { recursive: true, force: true });
  });

  await t.test('fail gracefully when no auth.json exists', () => {
    const res = runCLI(['save', 'test-acc'], testEnv);
    assert.strictEqual(res.status, 1, 'Should exit with error code');
    assert.ok(res.stderr.includes('Missing opencode auth file'), 'Should complain about missing auth');
  });

  await t.test('save an account', () => {
    fs.mkdirSync(opencodeDir, { recursive: true });
    fs.writeFileSync(authPath, '{"dummy": "data1"}');

    const res = runCLI(['save', 'acc1'], testEnv);
    assert.strictEqual(res.status, 0);
    assert.ok(res.stdout.includes("Saved current opencode auth as 'acc1'"));

    // Verify files created
    assert.ok(fs.existsSync(path.join(accountsDir, 'acc1.json')), 'acc1.json should exist');
    assert.strictEqual(fs.readFileSync(path.join(accountsDir, 'acc1.json'), 'utf8'), '{"dummy": "data1"}');
    assert.strictEqual(fs.readFileSync(currentPath, 'utf8').trim(), 'acc1');
  });

  await t.test('list shows correct active account', () => {
    const res = runCLI(['list'], testEnv);
    assert.strictEqual(res.status, 0);
    assert.ok(res.stdout.includes('* acc1'));
  });

  await t.test('current outputs correct active account', () => {
    const res = runCLI(['current'], testEnv);
    assert.strictEqual(res.status, 0);
    assert.strictEqual(res.stdout.trim(), 'acc1');
  });

  await t.test('save a second account and switch back', () => {
    // Simulate logging into a second account manually (overwriting auth.json)
    fs.writeFileSync(authPath, '{"dummy": "data2"}');

    let res = runCLI(['save', 'acc2'], testEnv);
    assert.strictEqual(res.status, 0);
    assert.strictEqual(fs.readFileSync(currentPath, 'utf8').trim(), 'acc2');

    res = runCLI(['list'], testEnv);
    assert.ok(res.stdout.includes('* acc2'), 'acc2 is now active');
    assert.ok(res.stdout.includes('  acc1'), 'acc1 is not active');

    // Use back to acc1
    res = runCLI(['use', 'acc1'], testEnv);
    assert.strictEqual(res.status, 0);
    assert.ok(res.stdout.includes("Switched opencode auth to 'acc1'"));

    // Verify auth.json restored to acc1 data
    assert.strictEqual(fs.readFileSync(authPath, 'utf8'), '{"dummy": "data1"}');
    assert.strictEqual(fs.readFileSync(currentPath, 'utf8').trim(), 'acc1');
  });

  await t.test('remove an account', () => {
    let res = runCLI(['rm', 'acc2'], testEnv);
    assert.strictEqual(res.status, 0);
    assert.ok(res.stdout.includes("Removed saved opencode account 'acc2'"));
    assert.ok(!fs.existsSync(path.join(accountsDir, 'acc2.json')), 'acc2.json should have been removed');
  });

  await t.test('refuse to remove active account', () => {
    const res = runCLI(['rm', 'acc1'], testEnv);
    assert.strictEqual(res.status, 1);
    assert.ok(res.stderr.includes('Cannot remove active account'), 'Should complain about removing active');
    assert.ok(fs.existsSync(path.join(accountsDir, 'acc1.json')), 'acc1.json should still exist');
  });
});
