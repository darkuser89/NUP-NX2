# NUP Studio Help

## Getting started <!-- start -->

A `.nup` container can hold a base game, updates and downloadable content (DLC). Each package can have its own files, titles and artwork.

### Choose a task

1. **Browse a collection** · Press **⇧⌘O** and select a folder of NUPs. Library scans include subfolders and leave the originals unchanged.
2. **Edit a game** · Press **⌘O** or drag a NUP into the window. Choose the package at the top, then select **Contents** or **Metadata**.
3. **Create a NUP** · Press **⌘N**, select an extracted dump, review the suggested values and save the NUP outside the source folder.
4. **Save space** · Select one or more entries in the library and choose **Convert…**. Try Zstandard level 3 first and keep the originals while comparing the results.

### When does the original change?

For a read-only preview, choose **Container → Diagnose or repair a NUP…** with **⇧⌘D** before opening a NUP. Close the preview to leave the file unchanged.

Opening a file normally can automatically correct a mismatched package UUID, a recognized directory ordering problem or title IDs confirmed by `main.npdm`. Metadata repairs require a separate confirmation.

**Apply Changes** writes your draft to the original. **Save As…** creates a new NUP. Batch conversion has a separate option to permanently delete originals.

Search for **Needs review**, **NAS** or **LZ4B** in the field on the left. The search covers headings and text. Select a chapter to read it. Press **Esc** in the search field to clear the query.

## Library and selection <!-- library -->

Choose a library folder with **⇧⌘O** or drop it into the library. The app remembers the last folder it loaded successfully.

### Find a game

File names and sizes appear first. Titles, artwork and compression load in the background. A dash can mean that the information is still loading. Give network shares time to respond.

Use **⌘F** to search by title, file name or path. Switch between the list and covers. Press **⌘R** to rescan after changes in Finder.

Combine search with **Filter**. RAW includes fully uncompressed NUPs. Zstandard and LZ4B also include mixed containers using the selected codec.

**Duplicate title IDs only** compares base title IDs across the library. Check paths, versions and DLC before removing any files. Games sharing an ID may have different content.

### Library cache

NUP Studio keeps file paths, file revisions, titles, title IDs, versions, compression, DLC counts and small covers locally across launches. It still checks folders and file properties and reuses saved information for unchanged files. The volume must be available.

Use **Settings → Library cache** to turn caching off or clear the database. The database uses up to 64 MiB. If a NAS returns outdated information, clear the cache and press **⌘R**. This leaves games and the Finder preview cache untouched.

### Filenames from metadata

Select one or more NUPs and choose **Rename…**. Review the suggestions based on current metadata and deselect any unwanted changes. **Rename** applies the selected names in their existing folders. The last template used also supplies the editable suggestion when creating a NUP. You can turn this off under **Settings → Filename template** and edit the template there.

The default template is **{title} [{id}] [{version}]-{codec}**. Add **{dlc}** for the DLC count, for example **{title} [{id}] ({dlc} DLC)**. The .nup extension is added automatically. If the title is missing, choose a template without {title}.

Open, reserved or subsequently changed files are skipped. Name conflicts and volumes without safe renaming are also skipped. Cancelling stops further changes. Files already renamed keep their new names.

### Quick Look with the Space bar

Select a NUP in Finder and press **Space** to see the available title, cover, publisher, version, title ID, packages, updates, DLCs, compression and file size. The preview reads up to 5 MiB without unpacking game files. A dash for compression means the file table could not be fully evaluated within these limits. This works independently of automatic Finder thumbnails.

### Game covers in Finder

Use **NUP Studio → Settings → Game covers in Finder** to enable or disable the Quick Look extension. In Finder icon view, enable **Show icon preview** in the view options.

With previews enabled, select **Game card** for a red card with cover art or **Game icon only** for the embedded artwork alone. The app remembers your choice when you turn previews off.

If Finder still shows the old style, choose **Clear preview cache …** and reopen the folder. Only after confirmation will macOS clear cached previews for all file types. Rebuilding them may require additional disk reads.

Each request reads at most 1 MiB of the NUP. The extension prefers the base package’s main artwork and can use a localized image. Very small icons, missing artwork or the read limit can leave the standard red NUP card visible.

This option is off on first installation. Turning it off blocks new thumbnail reads of NUP files and unregisters the extension for your macOS account. If macOS registers it again, reads remain blocked. Cached images may remain visible. Library covers in NUP Studio are independent.

### Select several games

**⌘-click** toggles individual entries. **⇧-click** selects a range. **Select All** marks visible entries. Check the count before starting a batch.

Double-click a game to open it. **Back to Library** or **⌘2** takes you back to your selection and scroll position in the same collection.

## Check metadata <!-- metadata-check -->

**Needs review** means the app could not safely compare or correct the metadata. This status alone tells you nothing about the integrity of the game files. Read the detail below the file name.

### Read the summary

If the summary shows **89/89** checked, 0 repairable, 0 repaired and 31 needing review, the check is complete. There were 58 entries with no changes and 31 marked Needs review or Error. No NUP was repaired.

**No changes** · The comparison found nothing to correct. Use **Verify All Files** to check the game data.

**Repairable** · The entry lists proposed changes by package and field, such as missing localized titles or different artwork.

**Repaired** · The app saved the confirmed changes in the original NUP.

**Error** · Reading, checking or saving failed. Read the details, check the connection and permissions, then diagnose that NUP individually.

### What to do next

**No source data available for comparison.** The NUP can already have a display title or cover even if the game’s source files are missing or unreadable. Check **Contents** for `control.nacp` and matching `icon_*.dat` files in the right package. You can select a matching external NACP in **Metadata → Read from Source**.

**Run an individual container diagnosis first.** Press **⇧⌘D**, review the findings, confirm only the corrections you understand and check the metadata again.

### Repair a selection

1. Select NUPs in **Library** and click **Check Metadata**. This step leaves the files untouched.
2. Use **Hide unchanged entries** to focus on findings. It only changes what you see.
3. Review the proposals. The repair button appears when at least one NUP is repairable. Apply or discard pending edits and repeat the check before repairing.
4. **Repair All** writes supported changes directly to eligible originals. The count indicates how many NUPs are eligible. Game contents stay in place. Cancelling leaves completed repairs in effect.

## Titles, languages and covers <!-- metadata -->

Choose a package and open **Metadata**. The base game and an update can have different titles, versions and images.

### Read the game’s own data

**Read from Source → Read from This Package** fills missing fields. A `control.nacp` can provide titles, publisher, display version and localized names. Files such as `icon_German.dat` hold language-specific icons. Other DAT files can contain ordinary game data.

**Original game icons take priority.** They can replace custom covers even at the same or a lower resolution. An existing localized cover is preserved during repair if its original is unavailable. Review the preview before saving.

If editions exist under `control/` and `control/Acd_1/`, check the proposed path. A matching embedded NACP takes precedence. A related update follows the base edition and reads its own files. Ambiguous editions are left unchanged.

### Fill missing fields

Use **Choose NACP File…** for a matching file from your dump. Use **Choose Image…** for a PNG or JPEG, or **Copy Cover** between packages in the same NUP. **Stage Cover** in the library adds artwork to the draft.

**Fill 14 languages** fills empty entries with this package’s current title and cover while preserving existing translations and images. This creates no translations or extra in-game languages.

**Display Version** may show 1.0.2 while the internal NCM version remains 0.0.0. The latter belongs to the package identity. The visible version alone cannot establish the internal version.

## Editing and saving <!-- edits -->

One draft holds pending changes across every package in the open NUP. You can switch packages as you work. Clearing a text field removes that value when you save.

### Replace a file

1. Select the package and destination folder in **Contents**.
2. Mark the old file for removal. It appears struck through. Use **Undo Removal** to keep it.
3. Add the replacement under the same name in the same folder. A plus marks new files. Keep the source unchanged until saving finishes.

### Finish the draft

**Apply Changes (⌘S)** writes all staged edits to the original. Editing metadata alone does not repack the game.

**Save As… (⇧⌘S)** creates a complete new NUP with the edits. Allow space for all the game data. The original is preserved.

**Discard** clears pending changes across all packages. Earlier saves remain in effect. Force quitting can lose unsaved edits. If saving is disabled, check the draft message, field formats and write permissions.

## Verification and repair <!-- verify -->

### Which check should I use?

**Verify Structure** in the **…** menu checks the container layout. Use this for a quick first look at a large file.

**Verify All Files (⇧⌘R)** reads stored files, decompresses them as needed and compares SHA-256 checksums. The check continues after individual errors. An unreadable directory tree can block a complete check.

**Check Metadata** in the library compares fields such as titles and covers. A file can pass content verification and still need metadata corrections.

### Investigate a finding

1. Choose **Container → Diagnose or repair a NUP…** with **⇧⌘D**. This also works for NUPs that fail to open normally.
2. Check the package, path and proposal. `exefs/main.npdm` can confirm the program ID. `meta/*.cnmt` can confirm the package type and internal version. File names alone are insufficient.
3. Finish pending drafts and check again. **Repair Selection** writes the selected corrections to the original. The repair cannot reconstruct missing or damaged game data.
4. Verify the files with **⇧⌘R**. Open **Verification Report** for the last findings. **Select in File List** locates affected paths without deleting them.

A UUID identifies the container. The title ID identifies the program. A repair can reconnect existing RomFS entries if their location is unambiguous. Genuinely empty folders remain empty. Conflicting evidence blocks unsafe changes.

## Extract a NUP <!-- extract -->

**Extract entire NUP… (⇧⌘E)** writes all packages to a new dump folder. Choose a destination with enough space for the unpacked contents. The app checks SHA-256 during extraction.

### Why is the folder so small?

Some base packages contain just a few files. If you see only 55 MB, compare the unpacked sizes in the package picker. The update may hold most of the game.

Look in `base/` for the base game, `updates/<version>/` for updates and `dlc/<title ID>/<index>/` for DLC. The packages stay separate.

### Extract part of the game

Choose a package and select **Extract selected package only…** from **…**. Use **Extract ExeFS Only…** for program files or **Extract RomFS Only…** for game data when the corresponding folder exists.

## Create from a dump <!-- create -->

1. Press **⌘N** and choose the top-level dump folder or drop it into **Create**. The files must already be unencrypted.
2. Check title, publisher, version, artwork and languages. The app reads matching NACP files and icons. Leave the title ID blank to read it from `main.npdm` if available. A manual ID requires 16 hexadecimal characters.
3. Select RAW, Zstandard or LZ4B. Choose whether to keep `.listing` files. Use **Size preview** to estimate space.
4. Click **Create container…** and save outside the source folder. Keep the source files unchanged until the job finishes.

### Folder layout

The base can contain `exefs/` and `romfs/` directly or use `base/exefs/` and `base/romfs/`. Updates use paths such as `updates/458752/romfs/`. That number is the internal version.

DLC folders such as `dlc/040074a01bf13001/0/romfs/` contain a title ID and index. The app also supports `dlc-updates/` and `system/`.

Choose their common parent to include all packages. Empty base packages are skipped. Updates without a base are marked standalone. Symbolic links and special files can prevent packing.

## RAW, Zstandard and LZ4B <!-- compression -->

**RAW** stores data without compression. A RAW NUP is still a single container. Extract it if you need a folder of individual files.

**Zstandard (ZSTD)** offers levels 1 through 19. Try level 3 first. Higher levels may use more memory and CPU time. Compare the estimated savings with a trial run.

**LZ4B** offers fast block compression. ExeFS stays uncompressed. Savings depend on the content.

### Mixed compression and estimates

Files that do not shrink can remain RAW. A mix of RAW and Zstandard or RAW and LZ4B is a normal outcome.

**Estimate level** compares up to four Zstandard samples against levels 1 to 19. An estimate of **≈ 10** means level 10 matches the samples. Other encoder settings or several matches can make the result inconclusive.

**Size preview** samples up to six large files for compressed output. Shared data and differences across files affect the final size.

## Convert one file or a batch <!-- batch -->

### Create a converted copy

Finish any drafts and open **Container → Convert compression…**. Choose a format and an unused destination. Single conversion preserves the original. The suggested name replaces old suffixes, so `Game-RAW-ZSTD.nup` becomes `Game-LZ4B.nup` for LZ4B. The app identifies compression by content.

### Convert the entire library to RAW

1. Clear filters and search terms, choose **Select All** and check the count.
2. Choose **Convert…** and RAW. Fully RAW entries stay visible and are skipped. Mixed NUPs are converted to uncompressed RAW.
3. Choose **Next to original**, **One folder for all files** or **Choose for each file**. Check all paths. Existing targets are preserved.
4. Start the conversion. The app works through the queue in order and verifies the contents. Review each result.

### Permanent deletion

**Permanently delete originals after successful verification** is off for a new batch. If you enable and confirm it once for the batch, each original is permanently deleted **without using the Trash** as soon as its output is saved and verified. This includes outputs larger than their originals.

Skipped and failed items keep their originals. Cancelling cannot undo previous deletions. Keep this option off if you want to compare files yourself.

## Performance and free space <!-- performance -->

Open **Settings → Performance** with **⌘,**. Changes apply to the next job.

**Eco** uses up to two threads. **Balanced** uses up to eight. **Maximum performance** can use all available cores. **Custom** lets you set threads and a RAM budget.

The estimated Zstandard thread budget is capped at one quarter of physical RAM. Other app memory is additional. macOS Low Power Mode limits threads to two by default.

### Speed and time remaining

Zstandard can compress individual files in parallel starting at 16 MiB, or 32 MiB for levels 17–19. Small files, NAS throughput and verification may limit CPU use. A batch processes one NUP at a time.

**MB/s** measures uncompressed data processed. The app estimates time remaining for the current NUP and the batch. A dash is normal at the start of a phase.

### Disk space and sleep

The app checks space before each NUP. The original still takes space until the output is saved and verified. RAW output may be much larger. If the NAS cannot report capacity, check free space on the share.

**Prevent automatic sleep** keeps the Mac awake during packing, conversion and related checks. The display may turn off. Closing the lid or manually putting the Mac to sleep can interrupt a job.

## Pause, queue and NAS <!-- resume -->

**Pause** waits for a suitable processing point. A network operation can delay it. **Resume** continues the same job. **⌘.** cancels it.

### Continue after restarting

1. Choose **Save for later** when preparing a batch. Starting a batch also stores unfinished tasks locally.
2. Reconnect drives and choose **Resume queue …** in the library. Check source paths and targets, especially if you have changed libraries.
3. Start the batch again. A missing output starts from scratch. A completed matching output can be verified again after an interrupted check. Deleting originals requires fresh confirmation.

**Discard** in the queue removes the saved task list. Completed outputs stay in place.

### Lost NAS connection

For recognized connection errors the app waits and retries up to five times. Reconnect the share in Finder at the same path. The app stores no NAS credentials.

On SMB an output can be visible while it is being written. Wait for verification before opening or moving it. Normal cancellation cleans up unfinished output. After a crash the app checks recorded paths on launch, mount and wake. It only removes incomplete outputs it can positively identify as its own.

## Troubleshooting <!-- troubleshooting -->

### Original file changed

The draft or preview is out of date. Stop other writers, wait for synchronization and record unsaved input before discarding anything. Reopen the NUP and run a fresh check.

### Read-only file or metadata journal error

Press **⌘I** in Finder. Check the file lock, permissions on the file and parent folder, free space and the NAS connection. The app needs to create a small recovery journal next to the NUP. Reopen after changing permissions.

### Conflicting NPDM or unreadable language data

If the program file conflicts with an embedded metadata field, check both paths and the dump source. A file name cannot confirm a title ID. A recognized older field layout can have a separate metadata repair.

Keep the language list unchanged to preserve unreadable language records. Review any proposed field corrections first, then check the titles and icons by language.

### Damaged file or interrupted repair

For SHA-256 or decompression errors, note the package and path in **Verification Report** and check the source. Metadata changes cannot replace missing content.

After an interrupted repair, leave the NUP and its recovery journal together under their original names. Restore the connection and open the NUP normally to allow recovery.

## Shortcuts and display <!-- shortcuts -->

### Navigate

**⌘1 · ⌘2 · ⌘3** switch to Container, Library and Create. **⌘O** opens a NUP. **⇧⌘O** chooses a library. **⌘N** opens Create.

**⌘F** focuses search in the active view. **⌘R** rescans the library.

### Edit and verify

**⌘S** applies changes to the original. **⇧⌘S** saves a new NUP. **⇧⌘D** opens diagnosis. **⇧⌘R** verifies all files. **⇧⌘E** extracts all packages.

**⌘.** cancels the current job. **⌘W** closes the active window.

### Help and language

**⌘?** or **Help → NUP Studio Help** opens this guide. The question mark in the metadata check opens the results explanation.

**⌘,** opens Settings. Enable **Larger controls** or choose **App Language**. The offline guide follows the app language and is available in English, German and Romanian.
