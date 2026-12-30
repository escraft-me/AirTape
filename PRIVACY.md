# What leaves your Mac?

Recording uses a Core Audio process tap and optional microphone. AirTape captures no screen pixels. It has no analytics SDK or automatic diagnostic submission.

## Local storage

The default archive is ~/Documents/MeetingRecordings. Audio, unfinished sessions and Markdown may sync if you use a cloud-backed folder. Application Support/me.escraft.airtape holds settings, a path and duration index, airtape.log and credentials.json. Keys are stored in a separate plaintext file readable by the current user only. Treat the entire folder as private. Local logs can include device names and errors.

## Transcription

Automatic transcription starts off. Apple transcription runs on device after system language models download. Choosing a network profile and starting transcription sends the recording and configured parameters to that endpoint. Enabling automatic transcription applies your active profile to subsequent completed recordings. Check the destination and its retention policy. Use HTTPS for remote servers.

## Support

Copy and export are manual. The report includes versions, CPU family, input counts, configuration flags and fixed event categories. Unknown messages are discarded or replaced. Review reports before sharing. Never attach your archive or raw logs to public issues.
