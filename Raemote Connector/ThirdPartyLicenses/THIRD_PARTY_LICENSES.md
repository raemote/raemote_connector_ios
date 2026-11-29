# Third-party notices

This file indexes the license texts bundled with the iOS app. The full texts
live next to it in this directory and are copied into the app bundle, where
they can be read from **About → Third-party licenses**.

Raemote Connector itself is licensed AGPL-3.0-or-later. The components below
are used unmodified as Swift package dependencies (except for normal API
integration); no source code from them was copied into Raemote.

| Component | Used for | License | Bundled text |
| --- | --- | --- | --- |
| [Lakr233/libghostty-spm](https://github.com/Lakr233/libghostty-spm) | Terminal emulator (`GhosttyTerminal`) | MIT (includes Ghostty MIT notices) | `libghostty-spm-LICENSE.txt` |
| GhosttyTheme (part of libghostty-spm) | Terminal themes | MIT | `GhosttyTheme-LICENSE.txt` |
| bash-preexec (shipped inside libghostty-spm) | Shell integration resource | MIT | `bash-preexec-LICENSE.txt` |
| [Lakr233/DisplayLink](https://github.com/Lakr233/DisplayLink) | Display-link dependency of libghostty-spm | MIT | `DisplayLink-LICENSE.txt` |
| [n0-computer/iroh-ffi](https://github.com/n0-computer/iroh-ffi) | iroh Swift bindings | MIT OR Apache-2.0 | `iroh-ffi-LICENSE-MIT.txt`, `iroh-ffi-LICENSE-APACHE.txt` |
| [apple/swift-nio-ssh](https://github.com/apple/swift-nio-ssh) | SSH transport (client auth, channels) | Apache-2.0 | `swift-nio-ssh-LICENSE.txt` |
| [apple/swift-nio](https://github.com/apple/swift-nio) | NIO core / `NIOPosix` pipe bootstrap | Apache-2.0 | `swift-nio-LICENSE.txt`, `swift-nio-NOTICE.txt` |
| CNIOLLHTTP (part of swift-nio) | HTTP parsing | MIT | `CNIOLLHTTP-LICENSE.txt` |
| [apple/swift-crypto](https://github.com/apple/swift-crypto) | Cryptography used by swift-nio-ssh | Apache-2.0 | `swift-crypto-LICENSE.txt`, `swift-crypto-NOTICE.txt` |
| [apple/swift-atomics](https://github.com/apple/swift-atomics) | Concurrency primitives used by swift-nio-ssh | Apache-2.0 | `swift-atomics-LICENSE.txt` |

Note on the SSH terminal: the SSH protocol implementation is swift-nio-ssh;
Ghostty supplies only the terminal emulator. Neither the server's SSH
forwarding nor this client copies code from the `pigeons` project (MIT/Apache),
which was used only as a design reference. Raemote's own ALPN is
`raemote/ssh/0`.
