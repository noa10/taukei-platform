import {spawn} from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';

const args = process.argv.slice(2);
const path = `${process.env.TMPDIR || '/tmp'}/taukei-child-status-${process.pid}`;
const child = spawn(args[0], args.slice(1), {stdio: 'inherit'});

child.on('error', (error) => {
  console.error(`ALERT could not start child: ${error.message}`);
  fs.writeFileSync(path, '127');
  process.exitCode = 127;
});
child.on('exit', (code, signal) => {
  const status = code ?? 128 + (signal ? os.constants.signals[signal] : 0);
  fs.writeFileSync(path, String(status));
  process.exitCode = status;
});
