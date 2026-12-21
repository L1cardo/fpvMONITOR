import { execFileSync } from 'node:child_process';
import { join } from 'node:path';
import { appTasks } from '@ohos/hvigor-ohos-plugin';

// Refresh before Hvigor takes the ArkTS and resource input snapshots.
execFileSync('python3', [join(__dirname, 'sync.py')], { stdio: 'inherit' });

export default {
  system: appTasks,
  plugins: [],
};
