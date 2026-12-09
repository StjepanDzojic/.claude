---
name: pptx-deal-to-prismic-transaction
description: Turn one slide of a deal-closing / transaction-summary PowerPoint deck (like "2026 Deal Closing Portfolio") into a single "transaction" document in the MB Partners Prismic repository (mbpartners-website), including finding and optimizing the property photo. Use this whenever the user hands over a pptx of closed deals and asks to create, add, or import a transaction into Prismic, or asks to do "the same thing" for another slide/deal after having done one already. Each slide in these decks = one transaction record. Make sure to trigger this any time the user mentions "deal closing portfolio", "transaction slide", "add this deal to the CMS/website", or references turning a slide into a Prismic entry, even if they don't say "Prismic" explicitly.
---

# PPTX deal slide → Prismic transaction

Each slide in an MB Partners deal-closing deck is a single closed transaction (loan or sale) that becomes one document of the `transaction` custom type in the `mbpartners-website` Prismic repository. This skill captures the extraction and mapping workflow, plus a few field-mapping rules the user has explicitly corrected — follow those exactly, they are not guesses.

## Workflow

1. **Get the schema first.** Call `get_custom_type` for `transaction` in `mbpartners-website` before mapping anything — field ids and the checkbox options inside `property_group_type` / `product_group_type` can change.

2. **Extract the slide's text.** Copy the pptx into the working directory and run `markitdown deck.pptx`. Each slide appears under a `<!-- Slide number: N -->` marker in presentation order (verify this order against `<p:sldIdLst>` in `ppt/presentation.xml` — the slide files aren't necessarily numbered in display order).

3. **Find the real property photo — don't trust file order alone.** These decks are exported from Google Slides and often carry multiple images stacked in the exact same position/size (leftover drafts from earlier edits) inside a single slide's `<p:pic>` elements. Picking the first or highest-resolution one at a given position is a mistake — the one that actually renders is the *last* `<p:pic>` in document order at that position (later shapes draw on top). To confirm rather than guess: convert the slide to an image (`soffice.py --headless --convert-to pdf` then `pdftoppm`) and visually check which photo is actually showing before you use it. Do the same check for headshots if the slide has a team section — the visible photo at each position is what matters, not what's technically "sharper."

4. **Optimize the property photo for the three image fields.** The `transaction` type constrains three image fields to specific pixel sizes (check current constraints via `get_custom_type`, they were `image` 1120x1600, `card_image` 800x640, `featured_image` 1920x1040 at time of writing).
   - Use the bundled `scripts/process_property_image.py <source_image> <output_dir> 1120x1600 800x640 1920x1040` for this — don't reimplement it from scratch. It (a) detects and strips any decorative border/mat baked directly into the image's pixels (common on real-estate renderings — a black-frame-plus-white-mat that isn't a PowerPoint shape border, so cropping to aspect ratio without removing it first leaves black/white sliver edges in the output), by sampling pixel variance along a thin central strip near each edge rather than the full row/column (which would be contaminated by the perpendicular border), then (b) center-crops the clean photo to each target aspect ratio (never stretching), resizes with Lanczos, and applies a mild unsharp mask to counter softening.
   - Always inspect the raw source image file yourself before processing, not just the rendered slide — a border baked into the pixels can be invisible in the rendered slide if the slide layout crops it, so you won't notice it until you look at the source asset directly (or until the cropped output shows sliver edges).
   - **If the source is much smaller than a target (upscale > ~1.5x), don't stop to ask — just proceed using it for all three fields anyway, cropped/upscaled/sharpened the same way** (the script prints a note when this happens). Say so plainly in your summary afterward (state the source resolution and which fields got upscaled) — a soft image beats a missing one, and the user would rather see the tradeoff called out after the fact than be blocked on a question mid-task. Only pause to actually ask if the source is so small (e.g. under ~400px on its shorter side) that the result would be unusable rather than just soft, or if there's a genuinely better/different candidate image in the file worth surfacing instead.

5. **Map slide text to fields:**
   - `location`, `property_costs` (the headline dollar amount), `property_type` / `featured_property_type` (the project type line) — single-paragraph StructuredText, verbatim from the slide.
   - `info` — one paragraph per fact line (Project Type / LTV / LTC / Term / Rate / Guaranty), bold the label before the colon.
   - `overview` — the "Transaction Details" narrative, one paragraph per paragraph on the slide, verbatim (don't summarize or rewrite it).
   - `card_description` — a single short sentence summarizing the deal (amount, structure, location) for card/list views.
   - `date` — from the slide's month/year header; use the first of the month if no exact day is given.
   - `intermediaries_team` — **names only, one per paragraph line.** Do NOT include phone numbers, emails, or BRE license numbers here even though the slide shows them next to each name — those contact details belong to each person's own `member` document, not the transaction record. E.g. write "Tyler Cullen", not "Tyler Cullen — 415.686.1254 — TCULLEN@MBPARTNERS.COM — BRE#02139721".
   - `home_description` — **leave this empty.** It's a separate, deliberately-curated homepage blurb the user writes themselves; don't auto-fill it from the card description or overview.
   - `is_featured` and `is_featured_services` — **default both to `false`.** Only set either to `true` if the user explicitly says this deal should be featured on the homepage or services page.

6. **Property/product category checkboxes** (`property_group_type`, `product_group_type` groups): infer the product type confidently from the slide's headline (e.g. "CONSTRUCTION LOAN" → `construction: true`, rest false) — that's usually unambiguous. The property-type checkboxes (land/multifamily/retail/office/hospitality/industrial/specialty_use/sfr) are more judgment-based (e.g. "for-sale townhomes" could read as SFR or multifamily) — make your best call from the description and state the assumption in your summary; only stop to ask the user if it's genuinely a toss-up they'd care about.

7. **UID slug** — build from location + deal type (e.g. `flagstaff-az-construction-loan`), lowercase, hyphenated. Confirm with the user only if a slug in that pattern would collide with an existing document.

8. **Create in a release, not directly.** Call `create_release` (label it after the deal) and pass its id to `create_document` — a human publishes from the Prismic dashboard afterward.

9. **Uploading images — use Claude in Chrome, not `upload_asset`.** `upload_asset` needs a public HTTPS URL it fetches server-side, and the sandbox's outbound network is typically allowlisted and blocks generic file hosts (tmpfiles.org, imgur, raw.githubusercontent.com, even example.com all get proxy-blocked) — so don't waste time trying random hosts. Instead, drive the user's own browser directly:
   - Confirm a browser is connected with `list_connected_browsers` (Chrome extension, user must be logged into the Prismic dashboard). If none is connected, ask the user to open the Claude in Chrome extension and log into `mbpartners-website`, then retry.
   - Navigate to `https://prismic.io/dashboard` → click into the `mbpartners-website` repo tile → click "Media library" in the left sidebar (the direct `/media` URL path isn't stable, always click through the UI).
   - Use `find` to locate a file-input element for uploading (there are usually a few — header button, dropzone, bottom-of-page button all work). **Never click an upload button with `computer` first** — that opens a native OS file picker Claude can't see or interact with. Go straight to `file_upload` with the element's `ref` and the absolute paths to the optimized images.
   - After uploading, the images exist in the media library as ordinary assets — reference them the same way `upload_asset`/`search_assets` results are used (or simply verify visually via screenshot that filenames + dimensions match, then proceed to attach them to the document through the normal `create_document`/`update_document` flow — the Prismic MCP tools can pick up existing library assets via `search_assets` once they're there).
   - This fully replaces the old workaround of handing files to the user via `present_files` for manual upload — only fall back to that if no browser is connected and the user doesn't want to connect one.

10. **Ignore decorative/unrelated leftover images.** These decks sometimes contain stray images from other templates (e.g. a generic house rendering or stock office photo) sitting in the file but not actually visible on the rendered slide. Don't mistake these for the deal's property photo — the visual render check in step 3 is what prevents this.

## When doing multiple slides in one session

If the user asks you to repeat this for other slides after the first one, don't re-ask the property/product category or featured-flag questions from scratch each time — apply the same defaults (both featured flags false, home_description empty, team names-only) unless they tell you a specific slide should be handled differently.
