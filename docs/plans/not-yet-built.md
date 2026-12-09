# Not Yet Built: Feature Gap Register

Scope: Tracked, intentional gaps and unbuilt capabilities across Ambrosia.
This register is unified with the [Ambrosia Architectural Roadmap](roadmap.md).
See [CLAUDE.md](../../CLAUDE.md) for which topic doc to update when one of these ships.

This is a planning snapshot and may lag implementation. Verify the code and
current system docs before treating an entry as an unbuilt feature.

---

## Unbuilt Capabilities Mapped to Roadmap Phases

| Feature / Gap | Target Phase & Blueprint | Primary System Doc | Status |
| :--- | :--- | :--- | :--- |
| **EPUB Drag-and-Drop Ingestion & Safe Trashing** | [Phase 7 Roadmap](roadmap.md#phase-7) &bull; [`epub-import-and-safe-trashing-plan.md`](finished/epub-import-and-safe-trashing-plan.md) | [docs/calibre-library.md](../calibre-library.md) | **Implemented** ✅ |
| **Chapter-Level Comments & Next-in-Series Nav** | [Phase 8 Roadmap](roadmap.md#phase-8) &bull; [`phase8-reader-experience-series-navigation-plan.md`](undecided/phase8-reader-experience-series-navigation-plan.md) | [docs/reader.md](../reader.md) | **Partially built; remaining work active** 📋 |
| **UI Theme & Status Color Centralization** | [Phase 2/8 Roadmap](roadmap.md#phase-2) &bull; [`theme-centralization-plan.md`](finished/theme-centralization-plan.md) | [docs/library-ui.md](../library-ui.md) | **Implemented** ✅ |
| **Smart Searches & Hierarchical Collections** | [Phase 9 Roadmap](roadmap.md#phase-9) | [docs/metadb-and-migrations.md](../metadb-and-migrations.md) | **Planned** 🗓️ |
| **Favourite Authors & Author Subscriptions** | [Phase 9 Roadmap](roadmap.md#phase-9) | [docs/library-ui.md](../library-ui.md) | **Planned** 🗓️ |
| **Saved Quotes & Annotations Vault** | [Phase 10 Roadmap](roadmap.md#phase-10) &bull; [`ambrosia-annotations-nectar-parity-plan.md`](finished/ambrosia-annotations-nectar-parity-plan.md) &bull; [`obsidian-markdown-vault-export-plan.md`](undecided/obsidian-markdown-vault-export-plan.md) | [docs/annotations.md](../annotations.md) | **Partially built (Obsidian export planned)** 📋 |
| **Ranking UI & ELO Matchup Workflow** | [Phase 11 Roadmap](roadmap.md#phase-11) | [docs/metadb-and-migrations.md](../metadb-and-migrations.md) | **Planned** 🗓️ |
| **Full-Text Corpus Semantic Search & External Ingestion** | [Phase 12 Roadmap](roadmap.md#phase-12) &bull; [`fulltext-semantic-search-and-external-ingestion-plan.md`](undecided/fulltext-semantic-search-and-external-ingestion-plan.md) | [docs/search-and-filter.md](../search-and-filter.md) &bull; [docs/calibre-fts.md](../calibre-fts.md) | **Partially built; Chunker & ModelManager active** 📋 |
| **FTS Results Snippet Panel & Reader Jump** | [Phase 12 Roadmap](roadmap.md#phase-12) &bull; [`reader-energy-memory-and-progress-plan.md`](undecided/reader-energy-memory-and-progress-plan.md) | [docs/calibre-fts.md](../calibre-fts.md) | **Implemented** ✅ |
| **OPDS Catalog Server & Mobile Reading Bridge** | [Phase 13 Roadmap](roadmap.md#phase-13) | [docs/local-feed-server.md](../local-feed-server.md) | **Planned** 🗓️ |
| **AO3 Account Bridge (Kudos, Bookmarks, Read Later)**| [Phase 14 Roadmap](roadmap.md#phase-14) | [docs/ao3-metadata-extraction.md](../ao3-metadata-extraction.md) | **Planned** 🗓️ |

---

## Technical Performance & Low-Level Gaps

- **Progressive FTS grid updates**: Build only if benchmark in `CalibreFTSBenchmarkTests` shows warm p95 > 400 ms on a real library.
- **Index-completeness warning in UI**: `CalibreFTSLibrary.indexProgress()` exists; needs presentation indicator in library status bar.
- **Stemmed index (`books_fts_stemmed`) support**: Tokenizer supports stemming; query compiler currently targets unstemmed index.
- **Music integration**: Ambient soundscape / reading audio bridge (deferred to companion audio suite).
