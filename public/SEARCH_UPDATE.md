# Starlog live catalogue search update

The marketplace search now uses the live Starlog backend endpoint `/api/templates/search`, which queries Supabase's `search_templates` function and applies the selected design level against the live `templates.complexity_level` column.

Search covers the database catalogue rather than the frontend-generated design list. Category, subcategory, search term, sort order and design level are passed to the backend.

The current pricing and level labels in the latest Starlog frontend were preserved.
