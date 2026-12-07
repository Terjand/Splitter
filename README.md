# Splitter

A World of Warcraft: Forever addon that tracks what each group member makes during a session and splits the profit evenly.

## How it works

1. **Start a session** (`/split start`, the minimap button, or the window). Group members with Splitter get an invite to join.
2. **Loot.** Gold and items you loot while the session collects count toward the split. Anything that shows up in your bags while no vendor, mailbox, bank, auction house, trade or profession window is open counts as loot. This also catches personal loot.
3. **End looting.** New loot stops counting, but Splitter keeps following every item you got:
   - sold to a vendor (the vendor price, buybacks are undone)
   - put on the auction house: Splitter records what you listed it for, notices when it sells (the "buyer found" message, or your auction list when the AH is open), counts it at once at the listed price minus the 5% cut (a stack counts as sold in full and is corrected if part of it did not sell), and swaps in the real amount when the sale mail arrives; expired auctions go back to "still to sell"
   - traded to someone for gold (the gold you got)
   - traded or mailed to another session member (they follow it from then on)
   - mailed to one of your own characters (that character follows it for you)
   - kept by you at a value you agree on with the group
   - used up, disenchanted or given away (counts as nothing)
4. **Split.** Members' addons share their totals with each other. The Session page shows what each person made, the even share, and who pays whom. Click **I'm done selling** when you're finished and **Close** to save the result in History.

**My loot** lists your own items and what happened to each one. **All loot** lists every member's items, who looted them, what they sold for, and what is still to sell. Members share their item lists automatically.

Items not sold yet can count at their vendor price until they sell (Settings → Count unsold items).

Only players running Splitter take part in the split.

## Commands

| Command | What it does |
| --- | --- |
| `/split` | Open the window |
| `/split start [name]` | Start a session for your group |
| `/split end` | Stop collecting loot (sales still count) |
| `/split done` | Mark that you are done selling |
| `/split post` | Post the split to group chat |
| `/split sync` | Ask the other members for their numbers |
| `/split status` | Show the split in your chat window |

## Installing

Install from Wago, or copy the `Splitter` folder into your World of Warcraft: Forever `Interface/AddOns` folder.

## Releasing

Push a tag like `v1.0.0`. GitHub Actions packages the addon with the BigWigs packager and uploads it to GitHub Releases (and to Wago once `WAGO_API_TOKEN` and `## X-Wago-ID` are set).

## License

MIT
