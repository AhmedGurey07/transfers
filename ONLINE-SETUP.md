# Put SHAAFICI Inventory online

The GitHub Pages site is static, so it needs a hosted database. This setup uses Supabase for sign-in, shared orders, and drivers; GitHub Pages continues to host the website.

## 1. Create and secure the Supabase backend

1. Create a Supabase project at [supabase.com](https://supabase.com/).
2. In **Authentication → Users**, create the owner account first. The current schema seeds `engahmedgurey@gmail.com` as the workspace owner; change that email in the final `insert into public.workspace_user_roles` statement if the owner uses another address.
3. In **SQL Editor**, run the complete `supabase-schema.sql`. If the project was already initialized, run it again to ensure the workspace roles table, owner role, `profile-photos` storage bucket, and realtime catalog updates are present. Then run `supabase/migrations/20261208_workspace_permissions.sql` for both new and existing projects. If you rerun `supabase-schema.sql` later, rerun this permissions migration afterward.
4. In **Authentication → Providers → Email**, keep email/password sign-in enabled.
5. Disable public sign-ups in **Authentication → Settings**. The workspace owner creates accounts from the website's **Users** page; public self-registration remains disabled.
6. In **Authentication → URL Configuration**, set the Site URL to `https://ahmedgurey07.github.io/transfers/` and add it to the redirect URL allow list.
7. In **Project Settings → API**, copy the Project URL and the `anon`/publishable key. Never put a `service_role` or secret key in website files.

## 2. Deploy the Edge Functions

The browser cannot safely create or edit Auth users directly. The `manage-users` Edge Function performs those operations using Supabase's server-side service role key, and checks the caller's role on every request. It also lets the owner set per-user page and action permissions for Admin, Staff, and Driver accounts; permissions cannot grant owner-only controls or bypass branch/driver data boundaries. Deploy all updated Edge Functions after applying the permissions migration. It can create a **Driver** account linked to a saved driver. A linked driver can mark an assigned transfer as taken and submit a delivery confirmation with the recipient's name, phone number, and an optional delivery note. The transfer remains **In progress** until the owner or the admin assigned to that branch approves the confirmation; rejection returns it to **In progress** so the driver can correct the details and resubmit.

From the project folder, use the Supabase CLI:

```text
supabase login
supabase link --project-ref qkjljlgfiaggkpddzyoc
supabase functions deploy manage-users
supabase functions deploy manage-backups
supabase functions deploy manage-workflows
supabase functions deploy manage-driver-deliveries
```

Supabase provides `SUPABASE_URL`, `SUPABASE_ANON_KEY`, and `SUPABASE_SERVICE_ROLE_KEY` to Edge Functions. Do not copy the service-role key into `supabase-config.js`, GitHub, or the browser.

### In-app messages

Before using the Messages inbox or sending messages from the Users page, run `supabase/migrations/20261206_workspace_messages.sql` in the Supabase SQL Editor. It creates the private per-user inbox, owner-only send function, read-state policies, and realtime updates. Run `supabase/migrations/20261206_workspace_sent_messages.sql` afterward to show the owner's sent-message history and recipient read counts in the Messages page. Run `supabase/migrations/20261206_workspace_sent_message_controls.sql` to show recipient names and let the owner hide a sent message from their own Sent list; recipients keep their copies. No SMS provider or phone numbers are required.

All four Edge Functions check workspace roles server-side and use the service-role key only in Supabase. `manage-backups` lets the owner restore any location's backup and branch admins restore only their assigned branch's backup; it merges records without replacing existing orders, drivers, returns, or matching products. `manage-workflows` handles order, stock, and delivery approval decisions and lets owners or branch admins mark eligible driver transfers delivered, including selecting and delivering multiple transfers at once. `manage-driver-deliveries` lets a linked driver update only their assigned transfer's delivery progress.

### Multi-location database isolation

The database defines nine stable locations: Warehouse 200, Warehouse 150, Main Branch Store, JJR Store, IDC Store, NH Store, Dum Store, Borama Store, and ELEC Store. Admin, Staff, and Driver accounts have exactly one `location_id`; each can access only that branch's data. The owner has no location assignment and can access all locations. The owner assigns admins to branches from the Users page; multiple admins may be assigned to the same branch. Existing admin rows without a location are assigned to Warehouse 200 by the branch-admin migration and can then be reassigned by the owner. Existing staff/driver rows and orders from the legacy single-location workspace belong to Warehouse 200. An order's Branch is its destination and does not determine which location owns it. Order IDs use the owning branch's prefix (`WH2`, `WH1`, `MBS`, `JJS`, `IDS`, `NHS`, `DMS`, `BRS`, or `ELS`) followed by a continuously increasing number, such as `WH2-001`.

For a new database, run the complete `supabase-schema.sql`. For an existing project, run `supabase/migrations/20261123_multi_location_isolation.sql`, then `supabase/migrations/20261123_warehouse_200_existing_orders.sql` once, followed by `supabase/migrations/20261123_shared_drivers.sql`, `supabase/migrations/20261123_owner_driver_management.sql`, `supabase/migrations/20261123_branch_admins.sql`, `supabase/migrations/20261129_orders_updated_at_repair.sql`, `supabase/migrations/20261205_driver_phone_prefix.sql`, and `supabase/migrations/20261205_order_number_prefixes.sql` in the SQL Editor. The Warehouse 200 migration assigns all orders that exist at the time it runs to Warehouse 200; do not run it again after creating orders for other locations. The shared-drivers migration consolidates saved drivers by phone number. The owner-driver migration restricts editing and deleting shared driver records to the owner. The branch-admin migration assigns unassigned Admin accounts to Warehouse 200, scopes Admins to their assigned branch, and keeps user management owner-only. Deploy the updated `manage-users`, `manage-workflows`, `manage-driver-deliveries`, and `manage-backups` Edge Functions after the migrations are applied.
For an existing project, run `supabase/migrations/20261207_driver_delivery_rank.sql`, `supabase/migrations/20261207_driver_rank_assigned_orders.sql`, `supabase/migrations/20261207_driver_rank_signed_in_top_four.sql`, and then `supabase/migrations/20261207_driver_rank_profile_photos.sql`. Driver rankings include only active signed-in driver accounts with assigned orders. The rank RPC returns the signed-in driver's rank, whether they are at the top, and up to four other top drivers' display names, rank positions, and profile photo paths; it does not return their phone numbers or order totals.

### Branch order-number migration

For an existing Supabase project, apply `supabase/migrations/20261205_order_number_prefixes.sql` after the location and branch-admin migrations:

1. Sign in to the Supabase Dashboard and open **SQL Editor**.
2. Open `supabase/migrations/20261205_order_number_prefixes.sql` from this project and copy its full contents.
3. Paste the SQL into a new Supabase query and click **Run**.
4. Reload or sign in to SHAAFICI Inventory as the workspace owner. The owner app renumbers existing branch-assigned orders and updates both the database ID and the order data. Orders without a location are left unchanged until the owner assigns them a branch.
5. Confirm the new IDs in **All orders**. New orders then use the same branch prefixes and shared, collision-safe counters.

Keep the old browser data until the owner has loaded the updated app and verified the imported orders. The app maps previously renamed IDs before importing local copies, preventing migrated orders from being duplicated.

After applying both `20261205_driver_phone_prefix.sql` and `20261205_order_number_prefixes.sql`, run `supabase/migrations/20261206_workspace_startup_performance.sql` once. It adds owner-checked, one-time migration wrappers so driver and order normalization do not scan and rewrite workspace records on every sign-in or refresh. The app now loads the owner-only all-branch driver totals only when that report is opened, rather than delaying sign-in to fetch them.
For slow sign-ins or driver refreshes that report a statement timeout, run `supabase/migrations/20261206_workspace_order_rls_performance.sql` in the Supabase SQL Editor. It adds indexes for branch and driver order loading, evaluates linked driver details once per query instead of once per order row, and keeps the existing phone-or-name assignment rules and branch access. The migration is safe to rerun.
If an existing branch account reports `new row violates row-level security policy` while saving an order, catalog, Excel upload, PDF import, or returned tile, run `supabase/migrations/20261129_location_rls_repair.sql` once in the Supabase SQL Editor, then sign out and sign back in on the affected device. This recreates the location policies and repairs only users with no branch assignment.

`manage-users` exposes `locations: [{ id, name }]` and uses camelCase `locationId` in payloads and responses. Its `list-branch-users` action returns only active account names assigned to the requested branch; non-owner callers are restricted to their own assigned branch. The order form defaults Created by to the signed-in user's name and only offers registered users from that branch. Stable frontend IDs are `warehouse-200`, `warehouse-150`, `main-branch-store`, `jjr-store`, `idc-store`, `nh-store`, `dum-store`, `borama-store`, and `elec-store`. Admin, Staff, and Driver account create, invite, and update payloads require `locationId`; the owner has no branch assignment.

Each location has a separate catalog record. Only the owner switches the active location in the top bar; Admin, Staff, and Driver accounts are fixed to the location assigned to their account. Saved drivers are shared across branches, so any branch can select a driver when creating an order. From **Product catalog**, **Add product → Upload products** merges an Excel product list: matching product codes add the uploaded quantity to existing stock, and unmatched codes are added as new products. Each quantity added by an upload is also recorded in that product's item history as an **Excel upload** entry. Successful files are grouped in **Excel upload history**, which shows the total number of recorded uploads, every item line and quantity, and lets users print one upload or all uploads. For an existing code, the catalog's UOM is retained if the workbook's UOM differs; when no UOM is supplied, the catalog's existing unit is preserved. If a product was previously imported without a code, a later upload can match its name and attach the code without changing its existing quantity or creating a duplicate. After an upload, the catalog automatically shows only the affected products; use **Show all products** to clear that temporary filter. Q/ITEM distinguishes stock variants when a code has multiple entries. **Upload Excel workbook** replaces only the selected location's entire catalog and starts a new catalog cycle: TAKEN begins at zero, and only orders or adjustments recorded after that upload affect the new TAKEN values. Existing orders, adjustments, and item-history records remain available and are labeled as **Previous catalog cycle** entries. The browser parser expects a `SalesData` worksheet (or the first worksheet) with recognizable `PRODUCT`/`DESCRIPTION` and `QUANTITY` headers; it also reads `Q/ITEM`, `TAKEN`, `R/QUANTITY`, `UOM/N`, `UOM`, and `STS` when present. Other workbook layouts need a representative file so their column mapping can be added; do not upload a workbook until its columns are supported.

Before a successful **Upload Excel workbook** replacement, a non-empty current product list for that location is saved as its previous catalog version. Authorized users can select **Restore previous catalog** to bring it back; only the most recent prior version is retained, and restoring it saves the current list as the new previous version.

The SHAAFICI wordmark shows the signed-in user's assigned branch beneath it. For the owner, it follows the currently selected branch. The same branch label appears in order previews and printed order forms.

The **YEAR** selector switches the Overview, All orders, Returned tiles, Reports, and driver totals to a chosen year. Before the next calendar-year rollover, it opens on **All years** so the current view stays unchanged; when the new year begins, it switches automatically to that year. Earlier years remain available in the selector. The view is a display filter and does not delete or move records. Pending and In progress orders from earlier years stay in the current work list, marked as previous-year carryovers, but remain counted under their original year. Catalog stock and the continuously increasing order numbers are not reset.

On **Drivers**, the owner-only **Total Orders by Each Driver** button opens selected-year totals and a separate column for each branch. The report also charts non-deleted orders by branch and ranks the top 10 saved drivers by assigned orders. Deleted orders are excluded. The **Taken Transfers by each Driver** view remains available separately.

Only the workspace owner can create, edit, or assign Driver accounts. Each Driver account must be linked to a saved driver's phone number and assigned to a branch. After sign-in, a Driver can open only **Drivers → SHAAFICI Drivers**, and the database limits results to orders assigned to that linked phone number in the account's assigned branch. The driver dashboard includes charts for assigned transfers by branch and by date, filtered by the selected time period. Drivers can only update their assigned transfer's delivery progress through the `manage-driver-deliveries` Edge Function; the owner can approve or reject any delivery confirmation from **All orders → Approval requests**. Owners and branch admins can mark eligible transfers delivered directly from **Drivers → SHAAFICI Drivers**, including orders assigned to drivers without Driver accounts; these orders are shown as unregistered drivers and can be marked delivered one at a time or in a selection. The server checks each transfer's assigned location and records the admin action in its history. Delivery confirmations waiting at least four hours are highlighted for the owner and the relevant branch admin with their elapsed wait time. Orders can be marked as priority when created or edited; those orders appear first and are highlighted in the driver's delivery queue. Drivers cannot otherwise create or edit orders, read other drivers, or access the catalog, returns, or user list. The driver and admin/owner views show each assigned transfer's delivery state.

For an existing Supabase project, run `supabase/migrations/20261212_yearly_driver_rank.sql`, then `supabase/migrations/20261213_driver_delivered_order_leaderboard.sql`, and finally `supabase/migrations/20261213_driver_leaderboard_signed_in_only.sql` before publishing the driver-ranking update. The delivered-orders leaderboard and rank include only drivers linked to an active Driver login account. New projects get the same year-aware ranking and login-filtered leaderboard from `supabase-schema.sql`.

The schema also creates the public `profile-photos` Storage bucket. Signed-in users, including Drivers, can upload or replace photos only inside their own user-ID folder. Profile photos are publicly readable; do not upload private images. Drivers can open their profile from the top-right avatar to update their username, password, and profile photo.

If profile-photo uploads report **Bucket not found**, open **SQL Editor** for the same Supabase project configured in `supabase-config.js` and run the complete `supabase-schema.sql` again. Its storage-bucket statement creates the bucket if it is missing and safely updates its image and size limits if it already exists. The script also configures the per-user read, upload, and update policies required for profile photos.

## 3. Configure and publish the website

1. Edit `supabase-config.js` and set `url` and `anonKey` to the values from the Supabase project.
2. Commit and push changed website files to the `main` branch of the `transfers` GitHub repository. GitHub Pages deploys the online app automatically.
3. Open `https://ahmedgurey07.github.io/transfers/` and sign in with an invited account.
4. To use the shared online workspace locally, open `http://127.0.0.1:8765/` or open `index.html` directly as a `file://` page, then sign in. With Supabase configured, both use the shared online orders and drivers.

After `.github/workflows/publish-web-update.yml` is committed to `main`, the `Publish website update bundle` GitHub Actions workflow automatically runs `npm run update:web` after website files are pushed, then publishes the version metadata and bundle to GitHub Pages. Open [SHAAFICI Inventory](https://ahmedgurey07.github.io/transfers/) for the live app. Android users are prompted to tap **Update website** before signing in; the app downloads and verifies the latest website files without requiring an APK installation.

For changes to native Android code or plugins, run `npm run update:apk` from `android-app` and publish the generated `downloads/shaafici-order-desk-v*.apk` with the website files and manifests. Users must approve APK installation in Android. The first release containing the website-update feature must be installed manually by users on older APK versions.

The Supabase URL and anon/publishable key are browser-visible identifiers, not privileged secrets. Row-level security protects the role table so users can only read their own role. Only the workspace owner can open the Users page, create or edit accounts, assign users to branches, activate or deactivate users, and manage per-user permissions. Create a user by entering a username, email, initial password, role, and assigned branch when required. The account is created in Supabase Authentication and its workspace role is saved in `workspace_user_roles`; share the initial password with the user securely. The owner can select an Admin, Staff, or Driver account and choose its permitted pages and actions. Role defaults can be restored at any time. These grants never bypass assigned-branch or linked-driver data limits, and owner-only controls cannot be granted. By default, Admins can access branch management features, Staff have core order, catalog, return, and history access, and Drivers can view and update their assigned deliveries and read messages. The owner can customize each account's access independently; users must reload after a permission change. Users can open their profile from the top-right avatar to change their username, password, or photo. Password changes are self-service.

The website caches its app files and sign-in library after the first visit, and loads the Excel library only when an Excel feature is used. Repeat visits need less bandwidth; signing in and loading or saving shared workspace data still require an internet connection.

## Read-only offline access

For reliable app-shell caching across offline page loads, use the hosted HTTPS site or a localhost web server; `file://` pages do not register the service worker, and browser storage support for them varies. First visit the site online, sign in, and let the workspace finish loading so the app shell and your permitted data for the current location are cached on that browser profile. Owners/admins also need the online user list to load successfully for it to be included. Offline snapshots are isolated by user and location; older shared snapshots are intentionally not reused after this update.

If the connection drops during an active session, the app switches to read-only mode. To open the cached workspace after a reload, choose **Open cached workspace (read-only)** on the sign-in screen. Filters, navigation, and viewing remain available; creating, editing, approving, importing, and other data changes require reconnecting and reloading. The offline copy reflects the last successful online refresh and can be stale. Changes made elsewhere, access revocations, and account changes cannot be detected until the device reconnects.

The cached copy is stored locally in the browser and is not encrypted. Anyone with access to that browser profile can view it offline. Use only a trusted device and choose **Sign out** to clear the local copy. Offline access is limited to the data allowed for that account when it last refreshed; it is not shared or synchronized between devices.

## Existing browser data

The first admin sign-in while **Warehouse 200** is selected imports legacy browser orders and drivers that are not already online. Legacy orders without an explicit location are assigned to Warehouse 200; the Branch field is treated as the destination. Existing online records win if an order ID already exists. Driver accounts do not import legacy browser data. Keep the old browser data until you verify the migrated orders on the online site.

On the owner's **All orders** page, **Remove duplicates** finds active orders in the selected branch with the same transfer ID. It keeps the oldest order in each group, marks extra copies deleted, restores their catalog changes, and retains their activity history. Repeat this action for each branch. Local orders imported during sign-in are skipped when their transfer ID already exists online, so stale browser copies do not recreate duplicates.

The local source-file sync is provided by `Start Order Desk.cmd`; it reads the warehouse workbook and calculator files for the running local web server.

Returned tiles are saved in the separate `returned_tile_records` Supabase table without changing catalog stock. Each return records the signed-in user who saved it. For an existing project, run `supabase-returned-tiles.sql` in Supabase SQL Editor to enable the returns table and its access policies; the complete `supabase-schema.sql` also creates it for a new project. After publishing the latest website files, sign in from the online site and use **Returned tiles → Import Excel history**. The browser reads the `SalesData` worksheet and saves records directly to Supabase, so Excel history can be imported online without `Start Order Desk.cmd`. Re-importing the same workbook skips records already imported.

## Order, stock, reports, and backup features

The Overview and All orders pages use **Pending**, **In progress**, **Delivered**, and **Cancelled** statuses. Existing **Open** orders are shown as Pending and existing **Completed** orders as Delivered. Status pills cycle through all four statuses as usual. The driver's **Not delivered** queue is based on delivery-confirmation approval, not the order status: changing only an order's status to Delivered does not remove it. Transfers with a delivery request awaiting review appear under **Awaiting approval**, not **Not delivered**; rejected requests return to **Not delivered**. An order leaves those queues when the owner or the admin assigned to that branch approves its request, or an authorized admin marks it delivered directly from the driver dashboard. The driver can still submit a request for an assigned transfer whose order status was manually set to Delivered.

For products whose name contains **Staircase**, the order quantity calculator converts 96 pieces to 1 FLK, then 2 pieces to 1 CRT, with the remaining piece count shown as FIRI. For example, 101 becomes **1 FLK, 2 CRT, 1 FIRI**.

The **Gypsum Caag** area converter automatically adds its Panels, Angle, Main Tee, Bir 120, and Bir 60 quantity rows to the order as soon as an area is entered. Changing the area updates those generated rows instead of adding duplicates.

Overview count cards are clickable: order cards open the matching order list (including overdue orders), while **Total items**, **Low stock**, **Ended products**, and **Critical condition** open the matching catalog products.

Product Catalog separates stock conditions. **Low stock** includes non-ended products with a numeric **UOM/N** value from 1 through 20, inclusive. **Ended products** have an **R/QUANTITY** value of 0 or an **STS** value of **END**; they are excluded from Low stock. **Critical condition** includes products with a negative **R/QUANTITY** value. The low-stock range is fixed at 1–20; it is not user-configurable.

The owner can delete a product from any location's catalog, and a branch admin can delete products only from the assigned branch. The confirmation explains that existing orders and item history are kept.

**Notifications** are derived from saved order history: order creation, edits, and orders moved to In progress (shown as ready for delivery). Opening Notifications marks the current items as read; new events remain unread until Notifications is opened again. Unread counts are remembered per user and browser. These are in-app notifications, not email or browser push.

**Reports** filter orders, transfers, and returned tiles by the selected year, date range, product, and branch. Use **Export CSV** to download the currently filtered rows. The User activity log includes order history and return creation/edit records, with the recorded username. Item History shows the date and time for each record, and direct catalog quantity additions, reductions, or edits include the before/after quantity and the signed-in user.

**All orders** groups transfers by order date automatically. Click a date heading or choose an exact date to show that day's transfers; use **All dates** to clear date filters. The From/To filters can show a date range, and selecting **All orders** in the navigation resets the filters. Search fields also match order dates, and the All orders navigation badge counts active transfers on the selected date(s), or all active transfers when no date is selected. Other filters include branch, driver, product, and status. Owners and admins can search driver delivery notes and see matching orders in a separate **Orders with driver notes** section above the full order list. Filter those notes by text or exact date. Marking a note **Received** hides it from the unfiltered table, but received notes still appear when they match an active search; received status syncs with the order and resets if its driver note changes. **Overdue** uses calendar days: Pending orders are flagged after 2 days and In progress orders after 1 day.

New saved drivers use the **063** phone prefix. To migrate existing shared driver numbers and preserve linked driver accounts, apply `supabase/migrations/20261205_driver_phone_prefix.sql` in the Supabase SQL Editor. The owner app runs the migration when loading shared drivers. When numbers become identical after adding 063, the records are combined; the saved name with the most matching orders is retained, and linked driver accounts are moved to that record.

When a PDF product code matches one catalog item, the imported order uses the exact product name saved in the catalog, even if the PDF description differs. If the code matches multiple catalog variants, the imported order shows a required **Select catalog item** dropdown. If a numeric slash-suffix code has no exact catalog match, variants with the same base code are offered instead. Choose the exact variant so saving the order subtracts its quantity from that product's **TAKEN** value. Products may share a code while having different descriptions, even when their **Q/ITEM** values match. If descriptions are identical, their **Q/ITEM** values must differ so the order form can select the correct stock entry.

PDF imports check the Transfer ID against saved orders, ignoring differences in letter case and surrounding spaces. A previously saved PDF can still be imported for review, but saving another order with that Transfer ID is blocked.

**Stock reservations** shows the quantity reserved for Pending/In progress orders and the available catalog quantity. Staff stock adjustments are submitted as requests and do not change stock until the owner or the admin assigned to that branch approves them. Requests are reviewed in **All orders**. Approved orders/adjustments update the catalog.

**Scheduled report summaries** can be set to daily or weekly in Reports. The summary is generated in-app while the website is open, or the next time someone opens it after the selected interval; it is not an email or a server-side background job.

For an existing Supabase project, apply the branch-admin migration described above (and any earlier unapplied migrations), then deploy the updated `manage-workflows` and `manage-backups` functions. Until those backend changes are applied, branch-scoped approvals and restores will not work online.

The owner can export or restore a version-2 JSON backup for any selected location. A branch admin can back up or restore only the assigned branch. Each backup covers one location's orders, returned tiles, and catalog data/settings, and includes the shared driver directory; the owner selects each location separately for a full multi-location backup. Backups never include Supabase accounts or passwords. Restore adds records that are missing online; matching existing orders, drivers, returns, and products are preserved. Saved catalog settings are restored for the backup location. Keep downloaded backups in a secure location. Version-1 backups containing orders and drivers remain supported.

## Find SHAAFICI Inventory easily on a Windows PC

### Local version

1. Double-click `Install Order Desk.cmd` in the project folder.
2. Open **SHAAFICI Inventory** from the Desktop or Windows Start menu.

These shortcuts open the online website in an app-style window without browser tabs or an address bar, and use the SHAAFICI logo. Microsoft Edge supplies the Windows web-app runtime; it does not open a normal browser window. The installer also attempts to pin the Start menu shortcut to the taskbar. If Windows does not allow automatic pinning, right-click **SHAAFICI Inventory** in the Start menu and choose **Pin to taskbar**. To remove the shortcuts, delete **SHAAFICI Inventory.lnk** from the Desktop and Start menu.

### Online version

After opening the published site in Microsoft Edge or Google Chrome, use the browser menu and choose **Install SHAAFICI Inventory** (or **Apps → Install this site as an app**). This creates an app entry in Windows without requiring the project folder.
