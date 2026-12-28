# Starlog live catalogue search update

Added `GET /api/templates/search` for the public marketplace.

Query parameters:
- `q`
- `category`
- `subcategory`
- `level`
- `sort`
- `limit`
- `offset`

The endpoint searches the existing Supabase `search_templates` database function and uses the live `templates.complexity_level` column for level filtering. No demo catalogue data is used by the marketplace search.
