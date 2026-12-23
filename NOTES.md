# Working notes – target 2026-12-java25 (#28301)

Running log of decisions, status and next steps for this repository (branch `2026-12-java25`). **Read this first when
resuming work**, then `README.md` (design/usage). Update it at the end of every work session.

## Goal

Update the Elexis target platform from `2025-03-java21` to **`2026-12-java25`** (Eclipse SimRel
2026-12 / 4.42, Java 25) and, at the same time, replace the old target build with a simpler approach.

## Decisions (and why)

| # | Decision | Reason |
|---|---|---|
| D1 | ~~Work in `new-structure/` on branch `2026-12-java25`; `../target` and `../bundles` stay untouched~~ – **superseded by D26** | Old structure keeps working until the new one is proven |
| D2 | One target file `target-definition/elexis.target` for Tycho **and** IDE; drop `elexis.tpd`, `ide.tpd`, `p2mirror.xml`, p2-maven-plugin | Old setup had several generated/duplicated sources that drifted apart |
| D3 | Third-party jars as **Maven locations** directly in the target (bnd wraps non-OSGi jars) instead of a self-built `maven-p2` repository | No intermediate repo to build/publish; Maven coordinates are kept (SBOM, #26797) |
| D4 | Non-OSGi jars used via `Require-Bundle` get an explicit `Bundle-SymbolicName` equal to the old maven-p2 name (e.g. `org.jfree.chart`, `org.jdom.2`, `com.h2database`) | Consumer manifests don't need to change |
| D5 | **Independent copy** (since D21: `target-definition -Parchive`, formerly an `archive/` module): mirror the complete *resolved* target platform (p2 + Maven, all 6 OS/arch combos; sources only partially, see D21) into one self-contained p2 repo, plus generated `ide.target` pointing only at it | User requirement: we must be able to build even if upstream repositories (Eclipse, Maven Central, …) vanish |
| D6 | Published archives are immutable; a changed target means a new version. **Exception (2026-12-21): until the first consumer/CI uses an archive it is a pre-release and may be replaced** (`build-archive.sh --replace`); patch/security updates of single bundles: see D22 | Reproducible builds; 2026-12-java25 was published on 2026-12-16 with jakarta.annotation-api 3.0.0 while only the user used it |
| D7 | ~~Consumers reference the target as Maven artifact `info.elexis.target:elexis:<version>`~~ – **superseded by D24** | The artifact is not deployed anywhere; the archive URL is simpler |
| D8 | Elexis-Server is no longer supported by this target (Jetty ee10/ee8/osgi-boot/websocket, servlet-api, equinox.http.*, oauth-filter, jersey-server removed; only Jetty 12 core for 3 test bundles) | Reduces target size and maintenance |
| D9 | Versions updated only within their current major line; major upgrades deferred | Keep the Java 25 migration separate from API-breaking library upgrades |
| D10 | Tycho 5.0.4 for the target build **and the consumers** (core switched 2026-12-21; `.mvn/extensions.xml` `tycho-build` must have the same version); requires Maven ≥ 3.9.9 and Java 21 to run; consumer compiler pin `ecj`/`jdt.core` 3.47.0 | Current Maven-location / mirror features; `mirror-target-platform`; `<target><uri>` |
| D11 | Own/re-packaged bundles are plain Maven modules in `bundles/`, published as Maven artifacts and consumed via Maven locations ("Maven approach"); `elexis-p2` is to disappear | One mechanism for all third-party content; Maven coordinates/SBOM; no IDE export |
| D12 | HAPI FHIR **8.12.1** (latest 8.x) as one merged bundle `info.elexis.target.hapi.fhir` (BSN kept), only HAPI's own jars inlined, third-party libs imported from the target | Upstream OSGi metadata unusable, split packages; core already used 8.x client jars. 9.x not considered yet |
| D13 | `bundles/` is not part of the Tycho reactor; version `<upstream>.<n>`, never SNAPSHOT/timestamp | Tycho resolves Maven locations before the reactor builds; reproducible target |
| D14 | Own Maven artifacts are hosted in a **static Maven repository at https://download.elexis.info/maven/**, created by `static-deploy-bundles.sh` and uploaded with rsync; published poms are flattened (no parent) | No token for reads (unlike GitHub Packages), no new infrastructure, same server/rsync workflow as the p2 sites; Maven Central/Nexus were more effort than needed |
| D15 | commons-dbcp2: **upstream classes unchanged with a fixed manifest** (2.14.0 → `2.14.0.2`, BSN `org.apache.commons.commons-dbcp2`, maven-bundle-plugin): `javax.transaction.xa` without `partial` (JRE), `javax.transaction` optional; replaces the source fork 2.13.100 | Upstream 2.14.0 still imports `javax.transaction.xa;partial=true;mandatory:=partial` (DBCP-571) and `javax.transaction`; only the `managed` package uses JTA, Elexis uses only the pool classes; no sources to maintain, update = version bump. (2.14.0.1 with shade relocation to jakarta was broken) |
| D16 | JAX-WS: **`bundles/jaxws.core`** (`info.elexis.target:jaxws.core` 4.0.5.0, BSN `info.elexis.target.jaxws.core`) = Metro `jaxws-rt` 4.0.5 + runtime libs inlined, exports only `jakarta.jws/xml.ws/xml.soap`, imports activation/annotation/JAXB API from the target; successor of the old PDE project `bundles/info.elexis.target.jaxws.core` 4.100.5 (removed, D26) | SimRel has only the APIs; 3 consumers `Require-Bundle` this BSN (bundle-version 4.0.3); the API's Provider lookup falls back to `Class.forName` inside the same bundle → no osgi-resource-locator/SPI Fly needed; same approach as the proven old bundle |
| D17 | JAX-RS in OSGi: **`bundles/jakarta.ws.rs-api` (3.1.0.1), `bundles/jersey-common`, `bundles/jersey-client` (3.1.12.1)** = upstream jars unchanged except `Bundle-Version`, `Require-Capability`, `Provide-Capability` (Ant `<manifest mode="update">`), upstream BSNs; Jersey location switched to `includeDependencyDepth="none"` with an explicit list so the stock three are not in the target | Without osgi.serviceloader metadata SPI Fly does not connect `ClientBuilder`/`RuntimeDelegate` to Jersey → `ClientBuilder.newBuilder()` fails ("Provider ... cannot be found", seen in core `JaxRsConsumerTest`). Old 3.1.99 patches compared: only the manifests differ (classes = compiler differences). Capabilities as in 3.1.99 (API: mandatory processor + ClientBuilder/RuntimeDelegate requirements; Jersey: providers, optional processor/registrar), minus a typo'd requirement in jersey-client |
| D18 | OpenCV: **`bundles/org.opencv` + 4 native fragments** (`info.elexis.target:org.opencv*` 4.13.0.1, same BSNs), **versions pinned** (OpenCV 4.13.0-1.5.13, JavaCPP/JavaCV 1.5.13, OpenBLAS 0.3.31-1.5.13, videoInput 0.200-1.5.9) | User: other versions caused problems. The jars in the old PDE projects `bundles/org.opencv*/lib` (removed, D26) were byte-identical to Maven Central (sha1, 2026-12-16) → fetched by coordinates, no binaries in git. Same structure as before (nested jars on `Bundle-ClassPath`, old Export-Package list, `Eclipse-ExtensibleAPI`, no Import-Package), so JavaCPP native loading is unchanged. Changes: `Eclipse-PlatformFilter` on the fragments, Windows fragment version fixed (was 4.10.0), consistent manifests. Only the host has a sources jar |
| D19 | **`org.apache.commons.logging` = Maven `commons-logging:commons-logging:1.2`** (own location, next to 1.4.0) | commons-logging 1.2 carries exactly that BSN (1.2.0), the same bundle as 2025-03's maven-p2; upstream renamed it to `org.apache.commons.commons-logging` from 1.3.0. (An alias bundle in `bundles/` was tried and removed on user request) |
| D20 | **Independent copy = static p2 repository** built by `archive/build-archive.sh`, published at `https://download.elexis.info/elexis/target/<target-name>/` (rsync, metadata last), with generated `ide.target` (only this URL, every unit with exact version) committed next to `elexis.target`. Workflow: work on `elexis.target` → validate in the IDE → build/publish the archive → CI uses the archive | User asked for a static repository to rsync, "best Maven"; p2 chosen because features/p2 metadata of SimRel etc. cannot live in a Maven repo. The script refuses to overwrite a published URL (D6), refuses unpublished own artifacts, and proves completeness by an offline resolution (`archive/verify`, `mvn -o`, file:// URL) |
| D21 | The archive is mirrored by **`target-platform-configuration:mirror-target-platform` in `target-definition` (`-Parchive`)**; the `archive` Maven module was removed (`archive/` keeps `build-archive.sh` + `verify/`). **Sources are not guaranteed** in the archive (2026-12-21: 254 of 829 units are sources – those the resolved platform contains anyway; `ide.target` sets `includeSource` then) | Tycho 5.0.4 source: `tycho-p2-extras:mirror` + `targetPlatformAsSource` mirrors only the module's resolved dependencies (`RepositoryReferenceTool`) → 1 unit; `mirror-target-platform` mirrors everything only for `eclipse-target-definition` projects, and those always ignore sources (`P2DependencyResolver`: `IncludeSourceMode.ignore` for the explicit mirror). `requireEagerResolve` only changes the timing, not the content. Sources are not needed for CI; the IDE uses `elexis.target` |
| D22 | **Patch/security updates of single bundles may be applied in place** to a published archive (`build-archive.sh --replace`), e.g. bundle 1.0.0 → 1.0.1 for a security fix; larger changes (new major/minor lines, added/removed libraries, new SimRel) still mean a new target version (D6). Every in-place patch is recorded in the log here and in `archive-info.txt` | User (2026-12-21): every build based on the target is a separate, self-contained run, so swapping a patch release in an already published target is not critical. Consequence: a rebuild of an old release may pick up the patched bundle – acceptable for security fixes |
| D23 | **JUnit 5.14.4 (Jupiter + vintage) next to JUnit 4.13.2**, all from SimRel 2026-12, versions pinned; **not JUnit 6.1.3** | Planned JUnit 4 → 5 migration (user, 2026-12-21). Only the 5.14 line has `junit-vintage-engine` (JUnit 4 tests on the JUnit platform) and matches `org.eclipse.jdt.junit5.runtime` ([5.14,6)); JUnit 6 in addition would duplicate all `org.junit.jupiter/platform` exports (cf. jakarta.annotation-api). JUnit 4 is unaffected: `org.junit` stays, Tycho surefire picks the provider from the test bundle's requirements |
| D24 | **Consumers use the archive target by URI**: `target-platform-configuration` `<target><uri>https://download.elexis.info/elexis/target/${elexis.target}/ide.target</uri></target>`, no p2 `<repositories>` (elexis-3-core, 2026-12-21) | Every unit with its exact version, only our own mirror is contacted (D5); no Maven deployment of the target artifact needed; `<uri>` is supported by Tycho 4.0.13 and 5.0.4 (checked in the plugin descriptors) |
| D25 | **Build image `ghcr.io/elexis/docker-build:2026-12-java25`** (`docker/`): `maven:3.10.3-eclipse-temurin-25-noble` with Maven replaced by **3.9.16** (sha512-checked from Central, `${MAVEN_HOME}/ref` kept), xvfb/SWT GTK/de_CH locale/Zurich TZ/jsign 5.0 as before, Tycho 5.0.4 + ecj 3.47.0 + lombok 1.18.48 prefetched | Official `maven:3.9-*` tags are gone; Tycho 5 needs Maven ≥ 3.9.9 but is built and tested against 3.9.x, not 3.10. Old-target builds must keep the 2025-03-java21 image (Pitfalls) |
| D26 | **`new-structure/` became the repository root (2026-12-23)** on branch `2026-12-java25`: old `target/` (tpd, p2mirror, ant, launch files, rsync scripts, README), old `bundles/` (PDE wrapper projects) and `.gitlab-ci.yml` removed; `target/docker` → `docker/`, `target/doc/service-stacks.md` → `doc/`. The old structure lives on in branch `2025-03-java21` | User request; the 2026-12 structure is proven (archive published, core builds against it). `docker/` instead of `target/docker`: `target/` is Maven's output directory of the root pom and git-ignored |
| D27 | **Generated archive target renamed `elexis-archive.target` → `ide.target`** (2026-12-23), published as `ide.target` next to the archive (server file renamed by the user 2026-12-23, `elexis-archive.target` gone); once the new target is final it is copied to elexis-3-core `ch.elexis.target/ide.target` (replacing the old 2025-03 one) | User: same name as before; the IDE and CI then use the identical file. Target name (set by the user) "Elexis <target-name>", e.g. "Elexis 2026-12-java25"; the generator writes the same |

## Status (2026-12-21, end of session – "good state")

* **Published:** https://download.elexis.info/elexis/target/2026-12-java25/ – rebuilt 2026-12-21 08:23 with
  `--replace` (D6 pre-release exception); `archive-info.txt` sha256 = current `elexis.target`; 829 units (254 sources);
  `p2unresolved.py` lists only the 8 accepted bundles (equinox http/jsp, help.base/webapp, jsch.core/ui).
  `target-definition/ide.target` is generated and matches.
* **Own bundles published** to https://download.elexis.info/maven/ (hapi.fhir 8.12.1.1, commons-dbcp2 2.14.0.2,
  jaxws.core 4.0.5.0, jakarta.ws.rs-api 3.1.0.1, jersey-common/-client 3.1.12.1, org.opencv* 4.13.0.1).
* **elexis-3-core builds and runs its tests against the archive** (Tycho 5.0.4, image 2026-12-java25) with the
  uncommitted switch; the user keeps `master` compatible with the old target and merges the switch later.
  Consumer-side status and the remaining work: `../TODO.md` (workspace root), section 1 = the switch.
* Branch `2026-12-java25` is local only (not pushed). `.vscode/` is IDE noise – don't commit.
* `target-definition/elexis.target` still has three comments mentioning `new-structure/bundles` – left unchanged on
  purpose, its sha256 is recorded in the published `archive-info.txt`; fix them with the next real target change.

## Next steps

1. Commit the restructuring (D26) and push `2026-12-java25`; build/push the image (`docker/build-and-push.sh`) if
   not done yet.
2. Merge the core switch (root `TODO.md` §1), then base, medelexis-3, medelexis-3-application – run
   `tools/check-consumers.py` first (dead bundle references in test poms/features fail the build one at a time).
3. Runtime verification after the switch (`TODO.md` §2: FHIR/HAPI 8, JAX-RS/JAX-WS, dbcp2, OpenCV, products).
4. **Update check** (open): a script/scheduled job that reports newer versions of the bundles in `elexis.target` –
   Maven coordinates (Central / `download.elexis.info/maven`, plus vulnerabilities, e.g. OWASP dependency-check /
   OSS Index / CycloneDX SBOM of the archive), p2 locations (newer SimRel/Nebula/NatTable/…) and the upstreams of
   `bundles/*`. `check-target.py --updates-only` is the starting point. Patch updates are applied in place (D22).
5. Open points in `README.md` (jdom 1/ktable for `org.iatrix`, httpmime/fluent, Chromium 138, major upgrades).
6. ~~After all consumers use 2026-12: remove the old structure, make `new-structure/` the repository root~~ – done
   2026-12-23 (D26); the old structure is on branch `2025-03-java21`.

## Pitfalls / lessons learned (2026-12-21, from the core switch)

* **Feature members are only required, not included**: a p2 location with a feature (e.g. the platform feature
  with `org.eclipse.swt.svg`) does not bring the feature's *dependencies* (JSVG). `build-archive.sh` step 4 /
  `tools/p2unresolved.py` lists bundles with unmet mandatory requirements – keep that list at the accepted 8.
* **Two versions of an API package** (jakarta.annotation-api 2.1.1 + 3.0.0, pdfbox 2.0.35 + 2.0.37) make the Equinox
  resolver try permutations: ~30 s startup in every PDE/Tycho test. Keep one version per API.
* **Tycho 5 compile classpath**: transitive dependencies are added with forbidden access, but only *wired* ones.
  Optional imports of a dependency (`jpa.entities` → EclipseLink, optional for myelexis-server portability) are not
  resolved for the consumer → statically woven entities fail to compile ("PersistenceWeaved cannot be resolved").
  Fix on the consumer: `Require-Bundle org.eclipse.persistence.core` (core `services.rcp`).
* **Stale build output survives `mvn clean`**: `jpa.entities/src-gen` (JPA metamodel, gitignored, outside `target/`)
  and p2 metadata of previously *installed* SNAPSHOTs in `~/.m2` (mounted into the build container) – an old
  `Import-Package` range kept failing after the manifest was fixed. Remedy: `-Dtycho.localArtifacts=ignore`, delete
  the artifact from `~/.m2`.
* **Dead references fail the build one module at a time** (test-pom `extraRequirements`/surefire `<dependencies>`,
  feature entries): removed bundles (Jetty ee10 alpn fragment, servlet API, Jersey server, JSch, `com.sun.mail.jakarta.mail`
  → Angus, `org.eclipse.collections` → `.api`/`.impl`, ECF filetransfer features → bundles, Orbit-era `javax.*` names).
  → `tools/check-consumers.py` finds all of them at once.
* **GreenMail 2.1.18** (new) enables STARTTLS in the sessions it creates (2.1.3 did not) → "Could not convert socket
  to TLS" in OSGi tests; tests switch it off on the session (`mail.<proto>.starttls.enable=false`).
* **Embedded Liquibase 4 + Tycho 5 test runtime**: Liquibase loads its services via the thread context class loader,
  which does not see the embedded `META-INF/services` → "Cannot find default log service". Run Liquibase calls with
  the bundle class loader as TCCL (`LiquibaseContextClassLoader`, core `ch.elexis.core.jpa`).
* **Woven JPA entities need EclipseLink on the consumer's compile classpath** ("The type
  org.eclipse.persistence.internal.weaving.PersistenceWeaved… cannot be resolved. It is indirectly referenced from
  required type ch.elexis.core.jpa.entities.…"): Tycho 5 adds only *wired* transitive dependencies; `jpa.entities`
  requires `org.eclipse.persistence.core` optionally (must stay that way), and base resolved with
  `optionalDependencies=ignore` → not wired. Fix (2026-12-23): base parent pom no longer ignores optional dependencies
  (as core/medelexis; the setting was for an `org.eclipse.rap.rwt` dependency that is gone; all optional deps of base
  resolve against the archive). Elsewhere: `Require-Bundle: org.eclipse.persistence.core` in the consumer (core
  `services.rcp`).
* **Old target + Java 25 runtime does not work**: the 2025-03 SPI Fly's ASM cannot read class files of major version 69
  ("Unsupported class file major version 69" while weaving) → services never start. Build the old target only with
  the 2025-03-java21 image (Java 21).
* **Tycho surefire config in the wrong plugin** (`text.docx.test`: inside `target-platform-configuration`) is silently
  ignored by Maven.

## Analysis: `info.elexis.target.hapi.fhir` (2026-12-16)

**Consumers** (Require-Bundle unless noted): core `ui.documents`, `fhir.model` (reexport), `findings.util`,
`fhir.mapper.r4`, `findings.fhir.model`; base `ch.icd10` (no RB, gets it via reexport/imports), `ch.ticode`,
`ehc.vacdoc`, `ehc.ui.vacdoc`, `ehc.core`, `mednet.webapi.core/.ui`, `fire.core`; medelexis `pea` (reexport),
`pea.mediorder`, `blueconnect.core`, `rdus.fhir` (+ `pea.ui`, `pea.mediorder.ui/.task` via reexport).
Also named in 3 test `pom.xml` (extra requirement) and ~45 `.launch` files → **keep the BSN**.

**API actually used:** `org.hl7.fhir.r4.model(.codesystems)` (~1000 refs), `org.hl7.fhir.instance.model.api`,
`org.hl7.fhir.exceptions`, `org.hl7.fhir.utilities.xhtml`, `ca.uhn.fhir.context/parser/model.*/rest.api/rest.gclient/
rest.param/rest.client.*/util/rest.server.exceptions` (the latter is in hapi-fhir-base). Only `FhirContext.forR4()`.
**Unused:** hapi-fhir-server, hapi-fhir-converter (drags in r5/r4b/dstu2016may/convertors), dstu3 structures,
validation resources (no FhirValidator / ValidationSupport). (A `org.hl7.fhir.dstu3.model.Practitioner` import in
core `FhirAttributeMapperProvider` was a bug – fixed by the user.)

**`ch.elexis.core.fhir.model` embeds extra HAPI jars** in `lib/`: client-apache-http5 **8.6.0** (only exists in
HAPI ≥ 8), client-okhttp 8.2.0 (+okhttp/okio/kotlin – no usage found), caching-api/-caffeine 7.2.3, caffeine –
mixed with the 7.x bundle. Fragile.

**Upstream HAPI OSGi metadata is broken** (checked 7.6.1, 8.6.1, 9.0.1): the jars have manifests and no split
packages, but `org.hl7.fhir.r4`/`utilities` import `ca.uhn.fhir.*` in a range that excludes the HAPI release they
ship with (e.g. core 6.4.0 → `[6.4,7)` vs base 7.6.1; 9.0.1 → `[8.10,9)`); `hapi-fhir-caching-api` has no manifest.
A Maven location cannot fix existing manifests (instructions apply only to jars without one) → using HAPI jars
directly in the target does not resolve. **A synthetic bundle remains necessary.**

**Implemented (D12):** `bundles/hapi.fhir` – inlines hapi-fhir-base, -client, -client-apache-http5, -structures-r4,
-caching-api, -caching-caffeine, org.hl7.fhir.r4 + utilities (core 6.9.12); merging also resolves the split packages
`ca.uhn.fhir.rest.client.apache`/`.tls` (client vs client-apache-http5). Exports: `ca.uhn.fhir.*`,
`org.hl7.fhir.instance.model.api`, `org.hl7.fhir.r4.hapi.*` at 8.12.1, other `org.hl7.fhir.*` at 6.9.12.
Mandatory imports: Jackson, Guava, Caffeine, ICU, commons-lang3/text/io/codec, HttpClient 4 + 5, SLF4J,
jakarta.annotation, JRE XML; all else optional. Added to the target: Jackson 2.23.1 (annotations 2.23),
Caffeine 3.3.1 (Maven), `jakarta.annotation-api` (SimRel unit). Cache lookup (`CacheFactory`, only used by
`HapiWorkerContext`) uses `ServiceLoader.load(Class)` → TCCL → Equinox context finder; works because provider and
caller are in the same bundle. Consumer-side work is in `../TODO.md` (workspace root).

## Log

* **2026-12-15** – Prototype created: new structure, `elexis.target` for SimRel 2026-12, archive module
  (on user request: independent copy in case source repositories vanish), helper scripts, README.
* **2026-12-16** – Added this NOTES.md (session context had been lost; notes reconstructed from the files).
  Analysed `info.elexis.target.hapi.fhir` consumers and upstream HAPI OSGi metadata (see section above).
  User decision: HAPI 8, Maven approach for own bundles. Created `bundles/` (hapi.fhir 8.12.1.0), target locations,
  `check-target.py` support for own artifacts, `.gitignore`. User fixed the dstu3 import in core
  `FhirAttributeMapperProvider`. Scope rule from the user: work only inside `new-structure/`; changes in other
  repos go to `TODO.md` in the workspace root for the user.
  Hosting decided (D14): static Maven repository https://download.elexis.info/maven/. Added
  `static-deploy-bundles.sh`, flatten-maven-plugin in `bundles/pom.xml` (published poms without parent; no more
  distributionManagement), `<repositories>` in the hapi.fhir location, publication check in `check-target.py`.
  Fixed `unpack-dependencies` (`excludeScope=test` excludes everything → `includeScope=runtime`). The user built and
  published hapi.fhir 8.12.1.0 to https://download.elexis.info/maven/ (now reachable from here). Verified: metadata,
  checksums, sources, SBOM, flattened pom OK; exports OK (ca.uhn.fhir.* 8.12.1, org.hl7.fhir.* 6.9.12), no
  third-party classes inlined, cache provider service present. **Bug:** every third-party import was optional –
  maven-bundle-plugin makes packages of `<optional>` dependencies (incl. transitive) optional imports, overriding
  Import-Package. Fix → 8.12.1.1: dependencies no longer optional, flatten removes `<dependencies>`/`<build>` from the
  published pom, explicit ranges for HttpClient 4/5 (jars on Central have no OSGi metadata), `-noimportjava`.
  `Private-Package: source` is harmless (resource folder `source/` of org.hl7.fhir.utilities).
  User deleted 8.12.1.0 from the server (nothing used it yet) and published **8.12.1.1 – verified OK**: checksums,
  sources, SBOM, pom without parent/dependencies/build; mandatory imports exactly Jackson [2.21,3), Caffeine [3.1,4),
  Guava [33.2,34), ICU, jakarta.annotation [2.1,4), commons-lang3/text/io/codec, HttpClient 4 [4.4,5) and 5
  [5.4,6)/[5.3,6), SLF4J [2.0,3), JRE XML; 157 optional; all mandatory ranges match the target (commons-io exports
  1.4.9999 and 2.22.0; SimRel httpclient5 5.6.5, httpcore5 5.5.0). The server metadata still listed 8.12.1.0 (the
  script merges what is on the server) → `static-deploy-bundles.sh` now drops versions whose pom is gone (also for
  already published modules) and rewrites the checksums; tested against the live repository.
  User's first full build: missing `org.apache.commons.logging` and `jakarta.inject.Singleton`. Cause (consumer side,
  → TODO.md): `Require-Bundle`/feature references to the Orbit name `org.apache.commons.logging` (now
  `org.apache.commons.commons-logging`); core `ch.elexis.core.jpa.model` uses `@Singleton` without importing
  `jakarta.inject`. jakarta.inject-api 2.0.1 was in the target via Jersey (Maven, identical to SimRel's) – now added
  explicitly as SimRel unit. dbcp2 fork analysed: still needed (D15), added as `bundles/commons-dbcp2` + target
  location (not yet built/published).
  User build: dbcp2 2.14.0.1 sources broke the target → the shade ManifestResourceTransformer also put the full OSGi
  manifest (same BSN/version) into the sources jar; additionally shade did not relocate `TransactionContext$1`
  (`javax/transaction/Status`). → **2.14.0.2**: no bytecode rewriting any more – upstream classes inlined with
  maven-bundle-plugin, `javax.transaction` optional import, `javax.transaction.xa` from the JRE, sources jar like
  hapi.fhir (plain manifest; checked: hapi.fhir sources are fine). D15 adjusted accordingly. shade removed.
  Missing `org.osgi.service.prefs` (came via a feature in 2025-03) → SimRel unit. Systematic check of all bundles
  named in consumer features/products against old target / SimRel → also added `httpcore5-h2` (SimRel) and the
  **CDI 4 API** from Maven (cdi-api 4.1.0, lang-model 4.1.0, interceptor-api 2.2.0, el-api 6.0.1; SimRel only has
  cdi-api 2.0.2 = javax; ~25 manifests import `jakarta.enterprise.context` [4,5)). `jakarta.servlet-api`: core
  `ch.elexis.core.rcp` imports it mandatorily (JAX-RS filters), application feature lists it + Jetty alpn client →
  **user decision: target stays without servlet API (D8 strict), consumers are cleaned up (TODO.md).**
  User build: missing `jakarta.xml.ws` and Jersey client. Jersey: none of the listed Jersey artifacts has
  `jersey-client` as compile dependency (proxy-client/hk2/media-* only depend on jersey-common) → added
  `jersey-client` 3.1.12 explicitly. JAX-WS: added `bundles/jaxws.core` 4.0.5.0 (D16) + Maven location; removed
  from the commented elexis-p2 block. Not built yet (no Java here); `check-target.py` OK apart from UNPUBL.
  User: core `JaxRsConsumerTest#jaxrsFunctionality` fails, "Provider for jakarta.ws.rs.client.ClientBuilder cannot
  be found" (stock Jersey, no SPI Fly metadata – expected, see README). → D17: three re-manifest modules, Jersey
  location depth=none with explicit list (hk2 3.0.6, osgi-resource-locator 1.0.4, javassist 3.33.0-GA,
  mimepull 1.11.0, jakarta.annotation-api 2.1.1); jakarta.validation-api 3.1.1 added explicitly (came via
  jersey-server before; Require-Bundle in two test bundles). Gson from Jersey's walk (2.13.1) gone, 2.15.0 stays.
  User: needs `org.opencv` (all of `../bundles/org.opencv*`, keep the versions) and `org.apache.commons.logging`.
  → D18 (5 modules, jars from Central, identical sha1) and D19 (first an alias bundle; user: just add it to the
  target → removed, Maven commons-logging 1.2 instead, which has the BSN `org.apache.commons.logging`). `static-deploy-bundles.sh`: the
  `-sources.jar` check now only applies to modules with a `sources-jar` execution. Commented elexis-p2 block removed
  from `elexis.target`. Dbcp2, jaxws.core and the JAX-RS trio are published (check-target no longer lists them).
  User: independent target for CI, only dependent on our mirror, rsync to
  https://download.elexis.info/elexis/target/2026-12-java25/ (404 today). → `archive/build-archive.sh` + `archive/verify`
  (D20). Tested without Maven using a fake `mvn` (2-unit repo): rejected with 120 missing units, nothing written to
  target-definition/. Real run pending (needs Java/Maven).
  User's first real run of `archive/build-archive.sh`: "p2.index is missing" – the real problem: the mirror contained
  only `a.jre.javase` (also Tycho's `targetPlatformRepository`). Tycho resolves the target platform lazily, the
  archive module (empty category) needs nothing → nothing loaded. Fix: `requireEagerResolve` in `archive/pom.xml`
  and `archive/verify/pom.xml` (the verify would otherwise pass trivially) + `-Dtycho.target.eager=true` in the
  script. The p2 mirror writes no `p2.index` → the script writes it; it fails fast if the mirror has < 100 units.
  Second run: still 1 unit – `requireEagerResolve` is only timing. Read the Tycho 5.0.4 sources → D21: mirror via
  `mirror-target-platform` in target-definition (`-Parchive`), archive module removed, archive without sources
  (`gen-archive-target.py` sets includeSource only if the archive has sources).
* **2026-12-21** – User: PDE test launches (`CoreServicesTest` etc.) pause ~30 s at startup. Thread dump: `main` in
  `EclipseStarter.refreshPackages`, Refresh Thread busy in the Felix resolver → slow resolution, not a lock (the
  Equinox state-change lock timeout of 30 s was the first suspect). Launch had `jakarta.annotation-api` 2.1.1
  (Maven, for Jersey 3.1 `[2.0,3)`) **and** 3.0.0 (SimRel unit). Checked: SimRel bundles need `[2.0,4)`, consumers
  `[2.1,3)`, no included SimRel feature contains the API → SimRel unit removed, only 2.1.1 remains. Second
  duplicate in the launch: `org.apache.commons.logging` exported by `jcl.over.slf4j` and `commons-logging` (and
  1.2 in the target) – not changed. Diagnosis if it persists: tracing `org.eclipse.osgi/resolver/uses` +
  `/permutation`.
  User: launch starts instantly with only 2.1.1. The published archive 2026-12-java25 (2026-12-16) still contains
  3.0.0 (also listed in `elexis-archive.target`) → user decision: replace the pre-release (D6 exception);
  `build-archive.sh --replace` prints overwrite + `--delete` (dry run first) rsync commands.

* **2026-12-21** – `build-archive.sh --replace` run OK: 850 units (848 ids, 262 sources), completeness ok, offline
  verify ok, jakarta.annotation-api only 2.1.1. Fixed false "Maven artifact not found by coordinates" warnings
  (31): units Tycho wrapped carry `maven-wrapped-groupId/...` instead of `maven-groupId/...` — check reads both now.
  Open: duplicate `org.apache.pdfbox`/`fontbox` 2.0.35 (strictly included by
  `org.eclipse.swtchart.feature`, via `swtchart.vectorgraphics2d`) next to Maven 2.0.37; consumers only use
  `org.eclipse.swtchart` → proposal: list that unit instead of the feature (needs archive rebuild + replace).
* **2026-12-21** – User: add an update check for the target bundles (security); patch updates may be applied in
  place to a published target with `--replace` (D22, Next steps 7).
* **2026-12-21** – JUnit 5.14.4 added to the SimRel location (D23): jupiter api/engine/params/migrationsupport,
  vintage engine, platform 1.14.4 (commons/engine/launcher/runner/suite-*), opentest4j 1.3.0, apiguardian 1.1.2,
  `org.eclipse.jdt.junit5.runtime`. Needs an archive rebuild + `--replace` (together with the open SwtChart/pdfbox change).
* **2026-12-21** – SwtChart: feature replaced by the bundle `org.eclipse.swtchart` (user: "do it") → pdfbox/fontbox
  2.0.35 and the unused bundles `swtchart.extensions/export/customcharts/vectorgraphics2d` leave the target; pdfbox
  only 2.0.37 (Maven). Needs an archive rebuild + `--replace`.
* **2026-12-21** – Core build failed: `org.eclipse.swt.svg` (platform feature) requires JSVG
  (`com.github.weisj.jsvg [2.1,3)`), which only gets *required*, not included → every UI bundle requiring
  `eclipse.swt;image.format=svg` (jface, workbench, p2.ui, …) unresolvable. Scan of the published archive: 18 bundles
  with unmet mandatory requirements. Fixed in `elexis.target`: + `com.github.weisj.jsvg` 2.2.0, + `org.eclipse.search.core`,
  + `httpclient5-win` (for ecf httpclient5.win32), + Jetty `alpn-client`/`alpn-java-client` 12.0.42 (jetty-client needs
  it, core application.feature includes both); WikiText feature → bundles `wikitext` + `wikitext.textile` (only ones used);
  removed `org.eclipse.e4.ui.swt.gtk.nl_*` (host gone). Accepted (unused, deliberately not in the target): equinox
  http.jetty/registry/servlet, jsp.jasper, help.webapp (servlet), help.base (Lucene), jsch.core/ui (JSch).
  New `tools/p2unresolved.py`, used by `build-archive.sh` step 4 (warnings, accepted list in the script).
  Needs an archive rebuild + `--replace`.
* **2026-12-21** – Archive rebuilt with all changes above (`--replace`, 08:23). **Consumer switch of elexis-3-core**
  (user permitted edits in core; uncommitted where new-target-only, see root `TODO.md` §1): `pom.xml` → archive URI
  (D24), Tycho 5.0.4, ecj 3.47.0; Docker image 2026-12-java25 defined in `../target/docker` (D25). Build iterations
  fixed (details in "Pitfalls"): stale `src-gen/Right_.java`; stale p2 metadata of an installed SNAPSHOT
  (`fhir.mapper.r4` HAPI range); EclipseLink types for woven entities (`services.rcp` Require-Bundle); dead test-pom
  and feature references (alpn fragment, servlet API, Jersey server/container, JSch, old JavaMail → Angus,
  `org.eclipse.collections` → `.api`/`.impl`, ECF filetransfer features → bundles, `io.curity.oauth-filter`);
  `CoreModelServiceTest.multiThreadConcurrent` (waits for and propagates task results); GreenMail STARTTLS;
  Liquibase TCCL. One run used Tycho 4 by mistake (ignore its results; only the Java 25/old-target pitfall is kept).
  Result: core builds and tests against the archive. New `tools/check-consumers.py` (dead references in features,
  test poms, Require-Bundle across all four repos); its 2026-12-21 findings for base/medelexis are in `TODO.md` §1 –
  notably the base parent pom requires `javax.xml`/`javax.servlet` for every module.
  Notes/TODO/README consolidated ("good state" before the switch merges).
* **2026-12-23** – Restructured (D26): `new-structure/*` moved to the repository root (git renames), `target/docker` →
  `docker/`, `target/doc/service-stacks.md` → `doc/`, old `target/`, `bundles/`, `.DS_Store` removed, `.gitignore`
  merged. Paths in README/NOTES/tools/bundle-pom comments adapted; `elexis.target` untouched (sha256 provenance).
* **2026-12-23** – D27: `target-definition/elexis-archive.target` → `ide.target` (generator, `build-archive.sh` rsync
  filters, README/NOTES). Server: the user renamed the published file to `ide.target` (old name gone, all four consumer
  poms use `ide.target`); its target name is still the old "Elexis (archive) <url>" → re-upload the repo file. Server
  `archive-info.txt` still names `new-structure/…` and `elexis-archive.target` (fixed on the next `build-archive.sh` run).
* **2026-12-23** – Core builds green against the archive (incl. docx JAXB fix: embedded JAXB dropped, imports from
  `jaxb-osgi`). elexis-3-base switch prepared and staged (root `TODO.md` §1); `tools/check-consumers.py` now works with
  `python3 -I` (own directory on `sys.path`).
* **2026-12-23** – Switch prepared and staged in all four consumer repos (core, base, medelexis-3,
  medelexis-3-application; root `TODO.md` §1): poms → archive URI + Tycho 5.0.4, `.mvn/extensions.xml`, CI images
  2026-12-java25 with `-Dtycho.localArtifacts=ignore`, dead test-pom references removed, `javax.servlet` test servers
  → Jetty `HttpStatus`. Additional checks: all mandatory Import-Package entries and the `.product` files resolve
  against the archive. Untracked `local_build.sh` per repo builds against the local upstream p2 sites.
