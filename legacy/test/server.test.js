import test from 'node:test';
import assert from 'node:assert';
import fs from 'fs';
import path from 'path';
import { fileURLToPath } from 'url';

const root = path.dirname(path.dirname(fileURLToPath(import.meta.url)));

test('motion and remapping protocol surfaces stay present', () => {
  const server = fs.readFileSync(path.join(root, 'server.js'), 'utf8');
  const controller = fs.readFileSync(path.join(root, 'controller.html'), 'utf8');
  const dashboard = fs.readFileSync(path.join(root, 'dashboard.html'), 'utf8');

  assert.match(server, /player\.mode = msg\.mode === "MOTION" \? "MOTION" : "TOUCH"/);
  assert.match(server, /sensitivity: clamp/);
  assert.match(server, /out\.controls = \{\}/);
  assert.match(controller, /DeviceOrientationEvent/);
  assert.match(controller, /type: "axis"/);
  assert.match(controller, /mappingAction/);
  assert.match(dashboard, /p\.mode === "MOTION"/);
});
