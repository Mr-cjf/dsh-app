// NOTE (Windows): authored without DevEco Studio/hvigor. Not built or validated
// here; verify on the OHOS side.
//
// Minimal HAR build script; the native part is built by src/main/cpp/CMakeLists.txt.
import { harTasks } from '@ohos/hvigor-ohos-plugin';

export default {
  system: harTasks, /* Built-in plugin of Hvigor. It cannot be modified. */
  plugins: []       /* Custom plugin to extend the functionality of Hvigor. */
}
