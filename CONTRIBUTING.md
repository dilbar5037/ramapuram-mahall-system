# Contributing

Thank you for contributing to the Ramapuram Mahall System.

## Reporting Issues

- Open an issue describing the bug or feature request, expected vs. actual behavior, and steps to reproduce.
- Do not include real resident data, phone numbers, credentials, or production URLs in issues or screenshots.

## Pull Requests

1. Fork the repository and create a branch from `main`.
2. Keep changes focused and minimal; avoid unrelated edits.
3. Run the relevant local checks below before opening a PR.
4. Open a pull request describing what changed and why.

## Running Tests Locally

### Flutter Web App

```bash
cd web_app
flutter pub get
flutter analyze --no-fatal-infos
flutter test --reporter compact
```

### Supabase Edge Functions (Deno)

```bash
deno test --allow-read supabase/functions/manage-committee-members/head_transfer.test.ts
deno test --allow-read supabase/functions/register-household/handler.test.ts
```

## Security & Privacy Rules

- Never commit `.env` files, service-role keys, API tokens, or `supabase/roles.sql`.
- Never commit real resident or household data. Use synthetic placeholder data in tests and examples.
- Report security vulnerabilities privately to the repository maintainer instead of opening a public issue.
