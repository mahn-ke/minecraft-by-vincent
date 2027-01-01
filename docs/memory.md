# Memory

Minecraft gets 2 GB (`heap` in `server.json`), the same as every old server (`-Xms2G -Xmx2G`).

Measured on hetzner2 on 2027-01-01:

| | GB |
|---|---|
| Installed RAM | 31.8 |
| Reserved by the Docker VM | 20 |
| Free | 3.5 |
| Memory Windows could still promise to programs, page file included | 5.4 |

Java needs memory beyond its heap, so expect 3 to 4 GB in total. That is about what was free, so memory is tight and the host's memory alert may fire.

If spark shows long garbage collection pauses or the server runs out of memory, raise `heap` to 3G or 4G after making room:

- Lower the Docker VM to 17 GB with 8 GB swap in `.wslconfig`. Its containers peaked at 14.7 GB RAM plus 5 GB swap over about 30 hours, so less is risky.
- Pause Folding@home (about 0.8 GB).
- Add RAM or move services to another machine.
