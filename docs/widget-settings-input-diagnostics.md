# Settings widget input diagnosis

The native drag source has opt-in, bounded logging (16 messages per mounted source).
It does not install event monitors or change event routing. Enable it **before the
Settings app process starts**:

```sh
BORING_NOTCH_WIDGET_INPUT_DEBUG=1 "/path/to/Boring Notch.app/Contents/MacOS/Boring Notch"
```

Quit the existing app first so the environment reaches the new process. Capture
`[WidgetInput]` messages in the terminal or Console. Alternatively, start this log
stream before reproducing:

```sh
log stream --style compact --predicate 'eventMessage CONTAINS "[WidgetInput]"'
```

1. Open Settings → Lock Screen and enable widgets. No screen locking is needed.
2. Drag a **placed canvas widget** directly from an off-center point, without a
   separate click first. A successful editor move-drag start selects that placement
   (replacing any other selection), so direct drag-to-Trash works. Failed starts
   leave selection unchanged; canvas clicks still select. Native drag targets are
   only used for placed widgets.
3. Open the bottom-left **+** picker and click a variant's top-right **+**. It adds
   at the exact display center through the editor transaction, not native dragging.
   Already placed identities are disabled; rejected adds keep the sheet open with
   a reason. Picker clicks do not emit native drag diagnostics.
4. Test Escape, release outside the canvas, and a valid canvas drop separately.
5. Capture the messages and macOS version. Reopen the pane to remount sources if
   the per-source logging budget is exhausted. Relaunch without the environment
   variable to disable diagnostics.

Interpretation:

- `layout`: reports actual native frame/bounds, window attachment, hidden state,
  and the receiver found by hit testing from the entire content-view boundary.
  A zero size or `sourceHit=false` warrants investigating enclosing layout and
  SwiftUI hit testing; assigning a frame in a unit test cannot rule this out.
- `hitTest reached source` but no `mouseDown`: the native target exists, but event
  dispatch/window activation or a competing recognizer needs investigation.
- `mouseDown` and `mouseUp selecting=true`: native click handler ran. Only canvas
  sources wire that handler to editor selection.
- `mouseDragged crossed threshold` then `beginDrag rejected`: routing worked;
  inspect editor eligibility/configuration rather than adding AppKit flags.
- `beginDrag accepted` and `starting native dragging session`: source startup ran.
  A subsequent failure needs drop/delegate/transaction investigation.
- `native session ended`: reports AppKit's operation; transaction retirement is
  still handled by the existing editor, including asynchronous drop completion.

Current evidence: an isolated offscreen AppKit/SwiftUI probe using a grouped Form,
horizontal ScrollView/LazyHStack, passive native preview, and transparent overlay
produced a nonzero source frame and routed a center hit through the hosting root
to the source. This does **not** reproduce or establish a fix for real Settings
input. The app-target regression test additionally checks the actual
`WidgetDragSource` hosting boundary and click dispatch without starting a native
drag session. The dependency-free package excludes Settings, so that regression
is app-target-only; a build-for-testing compiles it but does not execute it.
