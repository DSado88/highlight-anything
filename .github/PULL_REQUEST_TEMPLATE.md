## What changes for the user

## Checklist

- [ ] `swift format lint --strict -r Sources Tests` is clean
- [ ] `swift test` passes
- [ ] No app-specific code outside `Sources/HighlightCore/Adapters/` (the architecture lint agrees); baseline only lowered, never raised
- [ ] New adapter: registered in `StandardAdapters.swift` and has an `AdapterExample` with a lookalike
- [ ] Bug fix: a test that failed before the fix
- [ ] Tested by hand in (app, version):
