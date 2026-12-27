# 5 · Apple Watch (optional)

The Apple Watch app is part of the same project as the iPhone app and goes on the watch with it. It is left out unless you
ask for it. What it does is on the [Apple Watch](../remotes/apple-watch.md) page.

## Before you start

- An Apple Watch on **watchOS 11 or later**, paired with the iPhone you build faBolus for.
- The phone app already working on your iPhone: [Put it on your iPhone](build-app.md).

## Step 1: Make the project with the watch app

In Terminal, in the **faBolus** folder, run:

```sh
FABOLUS_APPLE_WATCH=1 ./scripts/generate-project.sh
```

If you use other options, such as `FABOLUS_TIME_SENSITIVE=1`, put them on the same line. Use the same command whenever you
make the project again: without it the watch app is left out.

<div class="cx2-check" markdown>
**Success looks like:** the line it prints has `Apple Watch: on` in it.
</div>

## Step 2: Sign and run

<ol class="cx2-steps">
<li>Open <strong>faBolus.xcodeproj</strong>. If Xcode offers to download its watchOS parts, accept.</li>
<li>Under <strong>TARGETS</strong>, check that <strong>faBolusWatch</strong> and <strong>faBolusWatchWidgets</strong> show your team in <strong>Signing &amp; Capabilities</strong>, as you did for the phone app.</li>
<li>Choose the <strong>faBolus</strong> scheme and your <strong>iPhone</strong>, and press <strong>Run</strong>.</li>
</ol>

## Step 3: Put it on the watch

<ol class="cx2-steps">
<li>Put the watch on your wrist and unlock it. Then plug the iPhone into the Mac with a cable, and tap <strong>Trust</strong> on the watch if it asks.</li>
<li>On the watch, turn on <strong>Settings → Privacy &amp; Security → Developer Mode</strong>. It appears once the Mac has seen the watch; the watch restarts.</li>
<li>On the iPhone, open Apple's <strong>Watch</strong> app. If faBolus isn't on the watch yet, scroll to it and tap <strong>Install</strong>.</li>
<li>Open faBolus on the watch, with the iPhone near.</li>
</ol>

<div class="cx2-check" markdown>
**Success looks like:** the watch shows the same glucose as the phone, and **Settings → Connected devices → Apple Watch** on
the phone says **Installed** or **Open**.
</div>

If **Developer Mode** isn't there, or the watch app won't install, see
[Troubleshooting](../troubleshoot.md#apple-watch).

The watch app has the iPhone app's version and is updated with it. It also stops opening when the phone app does: after 7
days with a free Apple account, or a year with a paid one.
