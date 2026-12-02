# CLAUDE.md

Guidance for Claude Code when working in this repository.

## Commit rules (mandatory)

- Author **and** committer of every commit must be the team identity:
  `olm-dataengineering <olmdataengineering@openlm.com>`.
  Do not commit as an individual developer. Use per-commit overrides so the
  global git config is left untouched:

  ```bash
  git -c user.name="olm-dataengineering" -c user.email="olmdataengineering@openlm.com" \
      commit -m "FIX: ..."
  ```

- **Never** add Claude / AI attribution: no `Co-Authored-By: Claude ...` trailer,
  no "Generated with Claude Code" line, in commits or pull request descriptions.
- Message prefixes (see CONTRIBUTING.md): `FIX:`, `FEAT:`, `MOD:`, `DOC:`, `CI:`.
  Reference the CVE ID(s) where one applies.

## Repository essentials

- `Dockerfile` strips vulnerable jars from the upstream Spark 4.0.1 distribution
  (stage 1) and replaces them from `Packages/` (stage 2).
- When bumping a jar in `Packages/`:
  - keep whole families version-consistent (jackson, log4j, netty, ...);
  - make sure the Dockerfile has a matching strip line for the upstream copy;
  - update any hard-coded filename in the Dockerfile (e.g. `jline-*.jar` COPY,
    `SPARK_DIST_CLASSPATH` for hadoop);
  - verify the downloaded jar is a real zip (`unzip -tqq`), never a saved 404 page;
  - update the version table and "Known accepted findings" in README.md.
- lz4-java 1.8.1+ lives under groupId `at.yawk.lz4`, not `org.lz4`.
- Do not commit `.tgz` distribution tarballs (GitHub 100 MB limit).
