# Public FAST playlist regression corpus

Derived from the five requested `playlists/*.m3u` files in
[BuddyChewChew/app-m3u-generator](https://github.com/BuddyChewChew/app-m3u-generator/tree/2fe25c89b226d5d4476f62d5b22f58d000a74ac5/playlists),
commit `2fe25c89b226d5d4476f62d5b22f58d000a74ac5` (captured 2026-12-15).
These are parser test data, not usable subscriptions or a stream availability claim.

| File | Entries |
| --- | ---: |
| plutotv_us.m3u | 464 |
| plex_us.m3u | 705 |
| samsungtvplus_us.m3u | 590 |
| roku_all.m3u | 255 |
| tubi_all.m3u | 176 |

Every original record, attribute, title, group, comment, ordering and line ending
is retained. All URLs are replaced with synthetic `fixture.invalid` addresses:
no source authority, path, query value, fragment or access token is retained.
Equal source URLs map to equal fixture URLs. Schemes, recognized file suffixes,
query keys and approximate URL lengths are retained (short URLs can grow).
Raw captures remain outside Git. Nothing in these tests fetches streams,
artwork, programme guides or a live provider.

`expected.json` records upstream source URLs, original and sanitized SHA-256/byte
counts, declared guides and independently decoded expected records. Its oracle
was produced with a strict, separate Python decoder for the inspected generator
schema (`#EXTINF:-1` followed by double-quoted attributes and one HTTP URL).
It rejects unrecognized lines/metadata and checks record counts and unique IDs;
it does not invoke or translate the production Swift parser. Expected IDs use
the documented SHA-256 of guide ID, display name and stream URL separated by
U+001F. Review fixture/oracle changes together; never regenerate expected values
from the implementation under test.

These five datasets do not represent commercial providers or the Xtream JSON protocol. The
synthetic syntax, cancellation, limit and malformed-input regressions complement
this corpus; passing these snapshots cannot guarantee all future providers.
