<!-- SPDX-License-Identifier: GPL-3.0-only -->

# Camera Control and 120 Hz tweak provenance

The Camera Control flashlight and Force 120 Hz tweaks adapt source from
projects maintained by `elixss`. The adapted code remains **GPL-3.0-only**;
retain its SPDX headers in the corresponding source files. Cyanide's other
code remains under its existing licenses. The GPL-3.0 text is available at
[`Cyanide/terminus/LICENSE-Terminus-GPL-3.0.txt`](../terminus/LICENSE-Terminus-GPL-3.0.txt).
This follows the GPL-3.0/AGPL-3.0 combination already documented in
[`NOTICE-Terminus.txt`](../terminus/NOTICE-Terminus.txt).

| Tweak | Source and version | Adaptation for Cyanide |
| --- | --- | --- |
| Camera Control flashlight | [`elixss/CameraTorch`](https://github.com/elixss/CameraTorch), [`camera_flashlight.inc` at `0392a9f5686ed8d5817364f90f5002160b96774d`](https://github.com/elixss/CameraTorch/blob/0392a9f5686ed8d5817364f90f5002160b96774d/Vendor/terminus/remote/camera_flashlight.inc) | Connect the native flashlight toggle and iOS double-click delay to Cyanide's tweak selection and RemoteCall lifecycle. |
| Force 120 Hz | [`elixss/SmoothEnabler`](https://github.com/elixss/SmoothEnabler), published base [`605f3a28b4c19d5f73e13d2493987974197d68c2`](https://github.com/elixss/SmoothEnabler/tree/605f3a28b4c19d5f73e13d2493987974197d68c2), file `Sources/terminus/remote/motion_120hz.inc` | Connect SpringBoard's QuartzCore option and the future-app launch environment to Cyanide's tweak selection and RemoteCall lifecycle. A later local refactor informed this port; the complete adapted source is included in this PR, with no unpublished build dependency. |

No additional copy of Terminus or its MIT-licensed bundled dependencies is
needed for these tweaks; Cyanide already vendors and credits those components.
The unpublished CameraTorch held-press draft is outside this provenance
entry and must not be presented as a verified part of this port.
