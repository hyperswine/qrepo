# FP-RISC SwiftUI host

`EmbeddedTransport.swift` runs a linked FP-RISC program on a host worker.
It sends JSON events and decodes JSON frames. Each app chooses its own event
and frame types and supplies its C entry point. The callbacks read one
malloc-owned event at a time and borrow each frame until the callback returns.

`NativeNode.swift` renders the frame's tree in SwiftUI. Supply
`NativeInteractions` to dispatch actions and read or write control values.
`project.fpr` projects the native subset of `std/view` into the JSON tree.
Node keys preserve control identity between frames.

The editor's `selection-list` role renders keyed rows in a SwiftUI sidebar.
The selected row comes from the FP-RISC frame. Changing selection dispatches
the row's action and argument through `NativeInteractions`. Disabled rows
and selecting the current row leave the model alone.

Use `NativeWindowContent` for a window with a toolbar. The root can contain
a `toolbar` child with ordinary action nodes. The host places those actions in
the window toolbar. QRepo's Save command also reads the same action node for
its title, enabled state, and event.

QRepo Editor and the counter use the same three source files. The counter
starts from a separate linked FP-RISC program, with its own model, actions,
and entry point. Build and run it on Apple Silicon with the pinned compiler.

```sh
./swiftui/example/build.sh
./build/counter/Counter
```

The build runs a smoke test that renders a SwiftUI frame offscreen and
dispatches the projected increment and reset actions. It checks the
returned FP-RISC state and closes the event stream.

## Shared layout and actions

The counter describes its layout, stable control keys and action payloads
in `scene.fpr`. The SwiftUI host projects that tree straight to the existing
JSON frame. The browser host lowers the same tree through `std/ui` and
`std/view` and maps actions into the Live message codec. Both hosts run
the model and update function in `example/counter.fpr`.

The shared subset covers stacks, headings, labels and buttons. QRepo
Editor's larger view continues to use the `std/view` projection.

With Node, Playwright and a Chromium binary available, run the browser test
from the checkout. Set `CHROME_BIN` if using a separately installed Chromium.

```sh
. ./fprisc-env.sh
mkdir -p build/counter
"$FPR" build swiftui/example/web.fpr --system=posix --harts 2 -o build/counter/CounterWeb
node swiftui/example/test_web.cjs "$PWD/build/counter/CounterWeb"
```

## Multiple native windows

Use **Open Second Counter** to open a second SwiftUI window. Both windows
use one linked runtime. Native frame and event messages carry a window ID,
and FP-RISC owns a separate counter for each ID. Closing the second window
and reopening it shows the same model for the running session. The native
smoke test renders both views and interleaves their actions.

With a restart-capable FP-RISC runtime, **Restart Runtime** closes the
current event stream and waits for teardown. It then starts a fresh
session in the same process. Both windows return to zero. The smoke test
runs twice against the same linked library and checks both initial models.
