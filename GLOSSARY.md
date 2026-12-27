# Domain Glossary

Shared domain vocabulary for `pkg-browser`.

- **Package Backend**: The deep module that owns all package-manager queries, mutations, package-name validation, platform detection, and privilege escalation behind one uniform interface.
- **Platform Adapter**: An implementation behind the Package Backend seam for a specific environment (`debian` using `apt`/`dpkg`, `termux` using `pkg`/`dpkg`, or `fake` for automated tests).
- **Package Catalog**: The cached list of all available and installed packages used to drive filtering, statistics, and interactive selection.
- **State Store**: The deep local-substitutable module that owns all cache and preference file paths, lazy directory creation, unified TTL staleness checks, atomic writes, and cache invalidation.
- **Preview Tab**: One of the four package inspection views (`info`, `deps`, `files`, `log`) rendered inside the interactive picker.
- **Preview Extractor**: The in-process module that parses raw package metadata, dependency lists, file classifications, size-bar metrics, and activity-log matches into structured data independent of output formatting.
- **Preview Renderer**: The deep dual-mode module that formats extracted preview data into either Markdown (for `glow`) or raw ANSI terminal output behind one mode resolver.
- **Fzf Runner**: The deep module that owns `fzf` capability probing, shared picker styling, safe subshell callback quoting, and keybinding-to-intent decoding behind one interface.
- **Activity Log**: The bounded local history of package actions (`install`, `remove`, `search`) stored in the cache directory.
