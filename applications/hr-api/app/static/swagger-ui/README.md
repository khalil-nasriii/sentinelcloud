# Vendored Swagger UI

Used only by the development `/docs` page (see `app/docs_ui.py`); production does not serve it.

| File | Source | SHA-256 |
|---|---|---|
| `swagger-ui-bundle.js` | npm `swagger-ui-dist@5.36.0`, unmodified | `b164c5a22535e40dae08c00271674a67e437ec195098c55fcedf8ffac7ac3c88` |
| `swagger-ui.css` | npm `swagger-ui-dist@5.36.0`, unmodified | `7eb9f5a125e4bc9b3f0b71869b66d1a3d7c501f972f53d44ef91c2ae6c5bda5e` |
| `LICENSE` | npm `swagger-ui-dist@5.36.0` (Apache-2.0) | `cfc7749b96f63bd31c3c42b5c471bf756814053e847c10f3eb003417bc523d30` |
| `swagger-init.js` | written for this project | |

Package integrity (npm registry): `sha512-Lt6/Kb0gXmLdiabLhvso4VdJP9V7qJWB0zh0gzeXUV3+CMOTzMmvpJRSXN7EAjfwixwmoi9ezDbLHiexC7lA9A==`.

To update: `npm pack swagger-ui-dist@<version>` in an empty folder, copy the three files, update this table.
