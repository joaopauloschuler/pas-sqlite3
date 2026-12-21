# SQLite in C and Free Pascal | The Night Shelf

The video replays the [bookshop demo](../CLI-DEMO.md) with SQLite 3.53.0
in C on the left and the Free Pascal port on the right. Edit the scenes
and narration in [video.yaml](video.yaml).

## Render the video

Use [schu-video-generator](https://github.com/joaopauloschuler/schu-video-generator)
from the `dev` branch at `a5f26285` for the `terminal_compare` scenes.
Install FFmpeg 4.4 or newer, Cairo and Pango, then run
`python -m pip install .` in the generator checkout to install `vidgen`.

The [audio](audio/) folder includes all 30 narration clips, generated
locally at no cost with Kokoro, plus their timings and hashes. You can
render without running text-to-speech again.

From the `pas-sqlite3` repository root, run these commands one at a time.

```bash
vidgen validate demo/video
vidgen render demo/video
```

Find `sqlite-side-by-side.mp4`, subtitles and chapter times in
`demo/video/output/`.

## Verify or recapture the sessions

Follow the [shell setup](../CLI-DEMO.md#build-and-check-the-shells).
From the repository root, run the verifier to compare both shells and
keep their databases and logs.

```bash
./demo/verify-cli-demo.sh --keep
```

To replace the [transcripts](transcripts/) with fresh runs, use
[capture.py](capture.py). It runs the verifier again and checks the
captured output, diagnostics and database bytes against the full runs.

```bash
python3 demo/video/capture.py
git diff -- demo/video/transcripts
```

The capture runs [cli-demo.sql](../cli-demo.sql) in batches and skips
the `.print` headings. The replay synchronizes the two sides with timing
edited for narration. In the savepoint and rollback scenes, the first
result has an unknown exit status because the shell is still running
inside a transaction.

Both shells reject a zero-copy sale on line 89 as expected and exit
with status 1 for that batch. The corrected sale brings each shop to
**7 receipts, 15 copies and $210 in revenue**. Each shell reads the
other's file successfully in read-only mode. All 24,576 bytes match
in the [recorded run](transcripts/verification.json).
