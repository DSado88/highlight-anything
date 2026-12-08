# Claude Code

@AGENTS.md

Claude-specific notes:

- Use the `HighlightAdapter` hooks rather than reaching across layers. When a task seems to need
  `if bundleID == …` outside `Sources/HighlightCore/Adapters/`, stop and add a hook instead.
- When reviewing a pull request that adds an adapter, check the contract example has a real
  lookalike (same words, different place) and that the precision claimed is honest.
