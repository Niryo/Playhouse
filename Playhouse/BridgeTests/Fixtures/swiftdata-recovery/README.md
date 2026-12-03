# Playhouse task store recovery fixtures

The standard macOS release directory is `~/Library/Application Support/Playhouse`.
The 0.1.x app also supported isolated worktree profiles under that directory.
Recovery looks in the directory of the active profile.

| Release | File | Schema signature |
| --- | --- | --- |
| v0.1.0, v0.1.1 | Playhouse-v2.store | Core Data `ZBOARDTASK` and `ZSTANDALONECHAT`, without parallel chat or OpenCode columns |
| v0.1.2, v0.1.3 | Playhouse-v2.store | Additional `ZPARALLELOFCHATID`, `ZPARALLELANCHORTURNID`, `ZPARALLELPROMPT`, `ZPARALLELISCLOSING` on `ZSTANDALONECHAT` |
| v0.1.4 | Playhouse-v2.store | Additional `ZOPENCODESESSIONID` on tasks and chats |
| v0.2.0 | Playhouse-v3.sqlite | GRDB `board_tasks`, `standalone_chats`, `store_meta`, `deleted_models`; SQLite user version 2 |
| Pre-v2 store recognized by all v0.1.x tags | Playhouse.store | Core Data `ZBOARDTASK`; the fixture predates submitted prompts and the standalone chat split |

`v014.store` and `pre-v2.store` come from the historical migration fixtures in
the parent of 92b94053. The former was made by the last SwiftData build
(e1721195), whose persisted schema matches v0.1.4. `v010.store` and
`v012.store` were made with SwiftData using the persisted model declarations
from the corresponding tags, then populated by projecting the matching columns
of `v014.store`. The first omits the parallel bubble row because its schema
did not support parallel chats. `wal/` contains a copy of the latest fixture
with one committed title change present only in the WAL and no shared-memory
file.

All tagged 0.1.x releases wrote v2, but could copy an older store from the same
directory, leaving both files behind. Recovery gives existing GRDB records and
tombstones priority, followed by v2 and then the older file. The previous
importer's filename-specific completion record still applies.
