# Product capture provenance

The `demo-03213-*` assets use the public Selective Remote Community 0.32.13 (176) DMG in an isolated macOS VM. The Hosts views show four synthetic profiles under Demo: Atlas, Boreal, Cedar, and Delta. Their hostnames end in `.example` and the username is `demo`. Captures used the local app without a Cloud session or remote connections.

Russian and English screenshots were captured independently. The RDP detail shows two selected extended virtual displays detected by macOS, with a primary display and two surfaces in the Windows layout. The workspace images crop out the VM window chrome. The hero images are downscaled from the workspace captures. The RDP images are crops of the actual settings screen. No interface text was added or redrawn.

The Terminal view shows the output of a local demo script with the Snippets inspector open. Both SFTP panes show synthetic files in the local Release Kit folder and its `releases` subfolder. The Snippets library shows three demo commands in Release Lab and the Local Terminal target. The guest account `qarelease` and all file names belong to the test fixture. These six images crop the VM title bar and the lower part of the window. The captures retain the actual labels displayed by the application.

## Earlier captures

The original eight scene images are window-only captures from an isolated copy of the Selective Remote 0.32.0 (163) candidate on macOS. All four views were captured separately in the app's Russian and English modes.

The capture profile contains four synthetic hosts with reserved `.example` names and the test username `demo`. The SFTP source contains only test files under a temporary demo directory. No real Personal Vault or Team Vault data, credentials, corporate addresses, or production connections were used.

The eight scene files are actual app UI: Hosts, Terminal, SFTP, and Snippets in each language. The service window title was cropped from every capture. The SFTP file-owner values, which macOS supplies from the local account, were masked in the file rows. No UI text was added or redrawn. Two smaller `hosts-hero` files are resampled derivatives of the corresponding full-resolution Hosts captures.

The Terminal capture shows a stopped local shell and the SFTP capture has no connected server. Those states are described beside the images on the page. Some controls inside the 0.32 candidate remain untranslated in English mode; the captures preserve the actual interface.

The two `rdp-displays` captures were supplied by the Owner from the 0.32 candidate. They show the same synthetic `.example` host names and a two-display RDP profile in RU and EN. Only the capture window's title bar was cropped; no app UI text was changed. Visual privacy review found no credentials, usernames, private paths, real hostnames, IP addresses, or production Vault data. The visible monitor model and display dimensions describe the demo capture hardware. Some display labels remain in Russian in the EN candidate capture.
