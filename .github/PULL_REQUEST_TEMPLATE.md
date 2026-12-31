<!-- Thanks for contributing to try-kuberocketci! -->

## What does this PR do?

<!-- A clear, concise description of the change and the motivation. -->

## Related issue

<!-- e.g. Closes #123. Remove if not applicable. -->

## Type of change

- [ ] Bug fix (non-breaking)
- [ ] New capability / component
- [ ] Version bump (Makefile / values)
- [ ] Documentation
- [ ] Other (please describe)

## How was this validated?

<!-- Which make targets did you run? Paste the relevant outcome. -->

- [ ] `SNAPSHOT=true make testbed` succeeds from zero
- [ ] `make e2e` ends green (MR → review → merge → build → deploy)
- [ ] Touched component target only (e.g. `make sonar`, `make argocd`) — specify:

```text
# paste relevant output / result here
```

## Checklist

- [ ] Change is idempotent (safe to re-run) and versions stay overridable
- [ ] `shellcheck` is clean on any modified scripts
- [ ] `README.md` / `docs/` updated if targets, ordering, versions, or creds changed
- [ ] I agree my contribution is licensed under Apache-2.0
