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

Under **Settings → Opening NUP files**, **Ask before repairing** is the default. Review the proposal and confirm the repair or close the preview. Recovering an interrupted change also requires confirmation.

**Automatically repair DLC references only** corrects the original file’s table of contents when you open it. This works for any game when a second table lists additional base game files and every changed entry matches one existing DLC unambiguously. The app compares internal paths and file records in both tables. Other repairs require confirmation. Library scans leave the file unchanged.

**Read only** locks editing the next time you open a file. You can still check and extract readable NUPs. Separate library actions remain available. **Repair automatically** allows recovery and unambiguous corrections to the original structure, package UUID, ordering and title IDs confirmed by `main.npdm`. Metadata changes still require separate confirmation.

**Apply Changes** writes your draft to the original. **Save As…** creates a new NUP. Batch conversion has a separate option to permanently delete originals.

Search for **Needs review**, **NAS** or **LZ4B** in the field on the left. The search covers headings and text. Select a chapter to read it. Press **Esc** in the search field to clear the query.

## Library and selection <!-- library -->

### Offline access and change detection

With the library cache enabled, the last known filenames, details and small covers remain visible when a drive is disconnected. Offline entries represent a saved snapshot. Use the available files filter to restrict actions to accessible games. You can refresh manually after reconnecting.

At startup cached items appear offline first. Folders refresh independently. The folder menu shows the last successful refresh. **Manual only** skips automatic refreshes even after waking from sleep. Nested libraries share this setting. Choose **Refresh now** to read the folder on demand. Statistics update as metadata arrives.

In **Settings → Library and network**, choose a network drive interval from 2 to 60 minutes. The default is 10 minutes. After slow or failed scans the delay increases up to two hours. You can refresh manually at any time. Disabling monitoring still allows the saved library to load at startup. Running jobs take priority.

**Log slow file access** is off by default. To investigate delays, enable it and filter Console on macOS by subsystem de.local.nupstudio and category NAS. It records the operation and duration for accesses taking at least two seconds, including on local drives. File names and paths are omitted.

### Collections, details and storage

Use Filter → Smart Collections → New Collection to combine size in GB, version, compression and missing metadata. Entries must meet every condition. For example, save a collection of uncompressed games of at least 10 GB.

Select a game and open the right inspector to see base packages, updates and DLC. Select two available NUPs to compare individual files. The quick check uses paths, sizes and stored checksums. Full verification also reads the contents.

Open Storage in the statistics panel. Estimate Savings tests samples from available RAW games with Zstandard level 3 on request. Actual output sizes may vary.

Use **⇧⌘O** to add one or more folders. The folder icon with a plus lets you add or remove library locations without deleting files. The app remembers your folders. Reconnect missing drives and press **⌘R** to refresh.

### Favorites and categories

Select games and use **Actions** or the context menu. Choose **Add to favorites** or **Categories → New category…**. A file can belong to multiple categories. Select a checked item again to remove its membership. **Filter** combines location, favorites, category and compression. Memberships are stored locally per file path.

### Statistics and comparison

Select the chart icon next to **Actions**. Choose the full library or the selection. Games are counted by title ID and DLC packages per NUP. Savings compare unpacked files to actual NUP sizes. **Versions** compares copies sharing a title ID. Click the yellow warning triangle in list or grid view to see which metadata is missing or why it could not be read.

**Auto-fill from NUP** reads the game’s application data and original icons. It fills missing title, publisher, display version and cover fields in the draft when available. Existing values are preserved. Review the draft and choose **Apply Changes** to save.

Choose **Edit metadata…** to open the draft for that game. If the display version is missing, the latest update is selected when available. Save with **Apply Changes**. For read errors or a missing title ID as the only issue, use the diagnostic option.

Choose **Matching content → Compare Contents**. Package kinds, internal paths, sizes and stored checksums narrow the candidates. Only possible matches undergo a full SHA-256 check. Outer filenames, covers, NUP metadata and compression may differ. Reading large files on a NAS can take time. No duplicates are deleted.

### Rename game folders and undo changes

**Actions → Rename game folders** suggests the title from the NUP. Review and confirm. Library roots, open or reserved paths and folders with other files are skipped. A Finder .DS_Store file is allowed.

Use **Actions → Undo rename** to review the last ten file and folder rename batches. Select a batch, check the original names and confirm **Undo**. History stores paths and file attributes only. Changed files and occupied destinations are skipped.

### Library overview and comparison

Choose **Library overview** to the left of the list and cover controls. The overview counts games once per title ID and totals the size of all NUPs. Savings include NUPs with a known unpacked size. Click a status, repeated title IDs or a folder to replace the current search, filters and selection with matching files. **Repair available** requires a completed check of the loaded revision with a proposed correction and no file errors.

Use the folder icon to add two separate library folders. Choose **Compare libraries…** in the overview or under **Actions**. Select the source and destination. The double arrow reverses the direction. The preview uses the loaded catalog. Expand a row to see paths and package details. The comparison detects different DLC IDs and versions even when counts match. Matching package versions do not guarantee identical file contents.

Select missing titles individually or together. **Copy selection…** shows the space required and destination before confirmation. Copies keep their filenames and go directly into the destination folder. Ambiguous matches, name conflicts and existing versions are skipped. Offline folders or incomplete destination data prevent copying. Press **⌘R** to rescan folders after changes.

Before writing, NUP Studio checks the destination inventory and available space when reported. It compares the SHA-256 checksums of the source and the copy read back from the destination, then verifies the unpacked contents before publishing each copy. Verifying large NUPs on a NAS can take time. Cancelling keeps completed copies. Original files and existing destination files are preserved.

**Recently added** in the sort menu and the **Added** column use the date the local library cache first recorded the path. Older entries without dates sort last. Renaming or removing and adding a file can give it a new date. Clearing the cache removes these dates.

### Find a game

File names and sizes appear first. Titles, artwork and compression load in the background. A dash can mean that the information is still loading. Give network shares time to respond.

Use **⌘F** to search by game title, file name, relative path, publisher, version or title ID. All search terms must match. For example, `Racing 1.10` can match “Racing” in the title and “1.10” in the version. Enter at least four consecutive hexadecimal digits of a main ID. A full ID also matches updates and DLC in the loaded package details.

Use the **arrows next to Filter** to sort the list and cover grid by path, title, size, date modified, version, DLC count or publisher. Choose the direction in the same menu. In the list use **Columns** to show additional fields or **Reset columns** to restore the defaults.

Use **Filter → Status** to find games without covers, NUPs with file errors or offline items. Click the chart icon, then click a nonempty row in **Library status** to show its files. This replaces the search, filters and selection. For a subset only the counts are shown.

The status comes from local history. **Fully verified** requires a successful check matching the loaded file revision. **Check pending** can include new or changed files. **File errors** requires a completed check reporting file errors. Missing metadata and unavailable drives appear separately. Press **⌘R** after changes in Finder.

Combine search with **Filter**. RAW includes fully uncompressed NUPs. Zstandard and LZ4B also include mixed containers using the selected codec.

**Duplicate title IDs only** compares base title IDs across the library. Check paths, versions and DLC before removing any files. Games sharing an ID may have different content.

### Library cache

NUP Studio keeps file paths, file revisions, titles, title IDs, versions, compression, DLC counts and small covers locally across launches. It still checks folders and file properties and reuses saved information for unchanged files. The volume must be available.

Use **Settings → Library cache** to turn caching off or clear the database. The database uses up to 64 MiB. If a NAS returns outdated information, clear the cache and press **⌘R**. This leaves games and the Finder preview cache untouched.

### Filenames from metadata

Select one or more NUPs and choose **Rename…**. Review the suggestions based on current metadata and deselect any unwanted changes. **Rename** applies the selected names in their existing folders. The last template used also supplies the editable suggestion when creating a NUP. You can turn this off under **Settings → Filename template** and edit the template there.

The default template is **{title} [{id}] [{version}]-{codec}**. Add **{dlc}** for the DLC count, for example **{title} [{id}] ({dlc} DLC)**. The .nup extension is added automatically. If the title is missing, choose a template without {title}.

On SMB shares without exclusive rename support, NUP Studio briefly reserves the destination name with an empty file or folder. It moves the original without copying game data. Avoid changing either name on other devices during this operation.

Open, reserved or subsequently changed files are skipped. Name conflicts and volumes without safe renaming are also skipped. Cancelling stops further changes. Files already renamed keep their new names.

### Quick Look with the Space bar

Select a NUP in Finder and press **Space** to see the available title, cover, publisher, version, title ID, packages, updates, DLCs, compression and file size. The preview reads up to 5 MiB without unpacking game files. A dash for compression means the file table could not be fully evaluated within these limits. This works independently of automatic Finder thumbnails.

### Game covers in Finder

Work in progress. Game covers in Finder are temporarily disabled. You can still press Space to preview a game. Covers in the library remain visible. Finder may still display previously cached thumbnails.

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
4. Select the NUPs and fields. **Fill in missing fields only** preserves existing text and custom covers. **Fill in** writes the changes to the selected originals.
5. **Full repair** can also correct field mappings and replace custom covers. Review and confirm the changes. The count refers to NUPs. Cancelling leaves completed changes in place.

## Titles, languages and covers <!-- metadata -->

### Language icons and missing covers

In Metadata, open the language icon overview to inspect artwork, languages and resolution. To fill gaps, choose a matching NUP or a dump with main.npdm. The title ID must match unambiguously. Original game icons take priority. Only missing covers are filled. Review the preview, stage your selection, then apply it.

### Transfer metadata and covers

Under **Import and export**, save text fields and localized titles as JSON. Import requires the same title ID, package kind and internal version. Populated fields replace the draft values. Empty fields preserve existing values.

Export the main or a localized cover as a separate image. Import via the image picker for that cover. Review the draft and choose **Apply** to update the NUP.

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

### Review findings

Before and after shows proposed metadata changes prior to repair. Unverifiable entries include a reason. After full verification you can search file errors by path, package number or message. When creating a NUP, the app automatically verifies every file using SHA-256 before making the output available.

### Verify the library

In **Actions**, choose **Verify entire library** or **Verify selection**. The first includes filtered-out entries in all loaded locations. Connect every drive and refresh first. Verification reads game data and reports problems without making repairs.

After a successful check the app compares file identity, size, timestamps, header and pending recovery journals. For unchanged files it shows the last successful verification date. To detect silent disk damage, use **Recheck All in Full** to read even unchanged files.

Export CSV for a spreadsheet or HTML for a browser. Exports include all completed entries regardless of display filters, with paths, dates and available failure details. Check for personal paths before sharing.

### Which check should I use?

**Verify Structure** in the **…** menu checks the container layout. Use this for a quick first look at a large file.

**Verify All Files (⇧⌘R)** reads stored files, decompresses them as needed and compares SHA-256 checksums. The check continues after individual errors. An unreadable directory tree can block a complete check.

**Check Metadata** in the library compares fields such as titles and covers. A file can pass content verification and still need metadata corrections.

### Restore damaged files from a second NUP

1. Open the damaged NUP and choose **Verify All Files (⇧⌘R)**. In the library report, **Verify Again and Repair from a Second NUP…** starts the same check.
2. If files failed verification, click **Choose Second NUP…** and select an intact copy. The table shows whether the title ID, package type, internal version, path, size and SHA-256 match for each file. NUP Studio reads the replacement data to verify it. Compression may differ.
3. Once every damaged file has a verified replacement, choose **Save Repaired Copy…**. Use a new filename and allow enough space for the entire NUP. Both inputs stay unchanged. The copy keeps the original metadata and covers. NUP Studio verifies every file in the copy before finishing.

Repair requires a readable, verified contents table with the original checksums. Without these details, the app cannot reliably identify matching data.

### Investigate a finding

1. Choose **Container → Diagnose or repair a NUP…** with **⇧⌘D**. This also works for NUPs that fail to open normally.
2. Check the package, path and proposal. `exefs/main.npdm` can confirm the program ID. `meta/*.cnmt` can confirm the package type and internal version. File names alone are insufficient.
3. Finish pending drafts and check again. **Repair Selection** writes the selected corrections to the original. For damaged file contents, use the separate option to repair from a second NUP.
4. Verify the files with **⇧⌘R**. Open **Verification Report** for the last findings. **Select in File List** locates affected paths without deleting them.

A UUID identifies the container. The title ID identifies the program. A repair can reconnect existing RomFS entries if their location is unambiguous. Genuinely empty folders remain empty. Conflicting evidence blocks unsafe changes.

## Extract a NUP <!-- extract -->

**Extract entire NUP… (⇧⌘E)** writes all packages to a new dump folder. Choose a destination with enough space for the unpacked contents. The app checks SHA-256 during extraction.

Before extraction, saving a copy or exporting, NUP Studio checks the destination and any available space reported by the drive. On SMB it may briefly reserve the destination name. Leave it unchanged on all devices until the operation finishes.

### Extract selection

Select files or folders in the active package. Use **Extract selection…** in the toolbar, context menu or **…** menu to save them in a new folder with their original paths. Selected folders include all descendants, even with a search active. Overlapping selections are written once. Extraction uses the saved archive. Apply pending file additions before extracting them.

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

### Extend a running batch

Drag additional NUP files from Finder into the running batch. They use the selected compression and go to the end of the queue. For individual destinations, choose a location. Later additions always keep their originals, even if you approved deletion earlier.

The completion action can quit the app or put the Mac to sleep for this run only. The default is no action. At least one conversion must succeed and the entire batch must finish without errors. You can cancel the countdown for 30 seconds.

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

### Charts and NAS limit

Charts show up to 60 seconds. CPU at 100% represents one fully occupied core. Memory is the app’s footprint in MiB. Throughput shows processed data or app I/O when no transfer rate is available. Choose the compact window during long jobs.

Set the NAS limit under Library and network in Settings. The rate applies to combined payload reads and writes in MB/s starting with the next job. Zero disables it. Other apps are unaffected.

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

### Jobs and history

Use the calendar icon in the conversion dialog to schedule a start directly. Use the list icon at the bottom right. Choose **Save for later** in the conversion dialog to prepare a queue. Move entries with the arrows. **Skip** removes a job and keeps the source. **Pause until a later batch** stops it at a safe point. It may restart from the beginning. A published output stays pending for verification. Use the play icon to enable a paused entry.

**Schedule start** runs the active entries once. Keep the Mac awake with the main window open. Pending edits and other jobs delay the start. If the time has passed, the queue runs when next available. **Start now**, **Retry failed jobs** and scheduled runs keep all originals. A manual start cancels the schedule.

**Job history** shows the start time, duration and average throughput for transfers, including waits and verification. If reconnecting fails, affected jobs remain queued and independent jobs continue.

### Restore earlier metadata

Choose **Change history** from a game’s context menu or in the container. History covers that path starting with version 1.6.2. It lists edits, repairs and successful full checks. **Previous cover** previews the earlier artwork if available.

**Undo…** restores the most recently saved metadata of all affected packages, including artwork. Check the path before confirming. The app rechecks the file before writing and rejects stale versions. Save pending edits first. Game content changes and structural repairs cannot be undone here.

The app keeps up to 1,000 local events with file paths across both histories. Previous metadata uses up to 32 MiB per edit and 128 MiB in total. Old snapshots expire automatically. **Clear history…** removes both histories including snapshots. NUP files and pending jobs are kept.

### Lost NAS connection

For recognized connection errors the app waits and retries up to five times. Reconnect the share in Finder at the same path. The app stores no NAS credentials.

On SMB an output can be visible while it is being written. Wait for verification before opening or moving it. Normal cancellation cleans up unfinished output. After a crash the app checks recorded paths on launch, mount and wake. It only removes incomplete outputs it can positively identify as its own.

**Cleanup pending …** means there are outputs awaiting review. Reconnect the drive and click the message to retry. Confirming the retry includes manual folders.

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

In Settings → Keyboard Shortcuts you can customize 14 commands. Reserved or duplicate combinations are blocked. The shortcuts below are the defaults.

### Finder services and jobs

Right-click one or more selected NUPs in Finder and open **Services**. **Convert NUPs…** opens batch options. **Verify NUPs** forces a complete check. **Extract NUPs…** asks for a destination and creates one new -Dump subfolder per file. Choose separate destinations for matching names. If a service is missing, check Keyboard → Keyboard Shortcuts → Services in macOS System Settings.

In Settings, control Dock progress, optional menu bar progress and notifications. Click the percentage in the menu bar to bring the job forward. macOS requires permission for notifications.

Under **Updates**, check manually or enable automatic checks. The app queries GitHub on activation at most once a day. Follow the link to the release page to decide whether to download and install it.

### Navigate

**⌘1 · ⌘2 · ⌘3** switch to Container, Library and Create. **⌘O** opens a NUP. **⇧⌘O** chooses a library. **⌘N** opens Create.

**⌘F** focuses search in the active view. **⌘R** rescans the library.

### Edit and verify

**⌘S** applies changes to the original. **⇧⌘S** saves a new NUP. **⇧⌘D** opens diagnosis. **⇧⌘R** verifies all files. **⇧⌘E** extracts all packages.

**⌘.** cancels the current job. **⌘W** closes the active window.

### Help and language

**⌘?** or **Help → NUP Studio Help** opens this guide. The question mark in the metadata check opens the results explanation.

**⌘,** opens Settings. Enable **Larger controls** or choose **App Language**. The offline guide follows the app language and is available in English, German and Romanian.
