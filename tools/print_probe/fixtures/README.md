# Print-permission fixtures

Small synthetic encrypted PDFs used by `print_probe` to check ABI 3 print
permissions. They contain a single 200 x 300 pt page and no user data.

Source: `Quirewise/quirewise-pdf-sdk` at tag `v0.66.0`
(commit `b4eaf90cdb1221114526b818fbd40a49659aab1d`),
`view/tests/data/pdf/permissions-print-*.pdf`. The same files are part of the
SDK's Apache-2.0 licensed test data and are covered by the reader's Apache-2.0
license.

| File | User password | Print permission |
|---|---|---|
| `permissions-print-allowed.pdf` | `user` | allowed |
| `permissions-print-denied.pdf` | `user` | denied (owner password `owner` grants printing) |
| `permissions-print-reduced.pdf` | `user` | reduced quality |
| `permissions-print-denied-scaling-none.pdf` | `user` | denied, `/PrintScaling /None` preference |

The probe only reads these files through the dynamically loaded DLL. It never
copies them into output artifacts.
