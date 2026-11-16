ROOT := $(abspath $(dir $(lastword $(MAKEFILE_LIST))))
APP := $(ROOT)/build/Winductor.app
BIN := $(APP)/Contents/MacOS/Winductor
LOG := $(HOME)/Library/Application Support/Winductor/logs/app.log
# Common app.log events observed in practice (override with make log FILTER=...)
FILTER ?= aftershock|debounce-extend|deferred-consume|deferred wid|give-up|topology-changed-while|perf|done ok
N ?= 50

.PHONY: help build test test-tsan test-tooling test-pi-guardrails check check-ui app dmg release setup-dist relaunch displays spaces debug log log-follow hooks issue

help:
	@echo "Targets:"
	@echo "  make build          swift build"
	@echo "  make test           swift test"
	@echo "  make test-tsan      swift test --sanitize=thread (required for concurrency changes)"
	@echo "  make check          Scripts/check.sh (same gate as pre-commit; not UI acceptance)"
	@echo "  make check-ui       Unit + real SDK/1x/2x UI reports; prepare app first; does not launch product"
	@echo "  make test-tooling   Agent-neutral acceptance/review regressions (Python 3.12+)"
	@echo "  make test-pi-guardrails  Pi-only extension regressions (first: npm ci --prefix .pi/extensions/codemode-guardrails)"
	@echo "  make app            Scripts/make-app.sh (release build + bundle + sign: Developer ID, or self-signed Winductor Dev)"
	@echo "  make dmg            Universal .app + unnotarized DMG (local distribution; recipient must allow first launch)"
	@echo "  make release        Scripts/release.sh (universal build + notarize + DMG + tag + GitHub Release; update VERSION and commit first)"
	@echo "  make setup-dist     Scripts/setup-distribution.sh (one-time: certificate, notary credentials, GitHub repo, reauthorize)"
	@echo "  make relaunch       test + app, stop old instance, open new app, verify launch follows build"
	@echo "  make displays       Current display count (DebugCLI list-spaces)"
	@echo "  make spaces         Full DebugCLI list-spaces output"
	@echo "  make debug ARGS=... Pass through to DebugCLI (list-presets / snapshot-now / restore / simulate-restore / undo / probe ...; ARGS=help for usage)"
	@echo "  make log            Key app.log events, tail -$(N) (override FILTER=regex N=line-count)"
	@echo "  make log-follow     tail -f app.log, filtered by FILTER"
	@echo "  make hooks          Enable .githooks (core.hooksPath)"
	@echo "  make issue NN=12 STATUS=claimed  Update ticket Status line (Scripts/issue-status)"

build:
	swift build --package-path "$(ROOT)"

test:
	swift test --package-path "$(ROOT)"

test-tsan:
	swift test --package-path "$(ROOT)" --sanitize=thread

check:
	bash "$(ROOT)/Scripts/check.sh"

# Agent-neutral: explicit UI acceptance, not a pre-commit requirement (real screens needed).
check-ui:
	python3 "$(ROOT)/Scripts/check-ui.py" --app "$(APP)" $(if $(OUT),--out "$(OUT)",)

test-tooling:
	python3 -m unittest discover -s "$(ROOT)/Tests/ToolingTests" -p 'test_*.py'

# Pi agent only; Node/npm is not required for the Swift app or generic checks.
test-pi-guardrails:
	npm test --prefix "$(ROOT)/.pi/extensions/codemode-guardrails"

app:
	bash "$(ROOT)/Scripts/make-app.sh"

dmg:
	RELEASE=1 bash "$(ROOT)/Scripts/make-app.sh"
	bash "$(ROOT)/Scripts/make-dmg.sh"

release:
	bash "$(ROOT)/Scripts/release.sh"

setup-dist:
	bash "$(ROOT)/Scripts/setup-distribution.sh"

relaunch: test
	bash "$(ROOT)/Scripts/make-app.sh"
	pkill -9 -x Winductor 2>/dev/null || true
	sleep 2
	open "$(APP)"
	@sleep 2
	@echo "Built: $$(stat -f %Sm "$(BIN)")"
	@echo "Started: $$(ps -o lstart= -p $$(pgrep -x Winductor))"

displays:
	@cd "$(ROOT)" && swift run -q DebugCLI list-spaces 2>/dev/null | grep -c '^display'

spaces:
	cd "$(ROOT)" && swift run -q DebugCLI list-spaces

debug:
	cd "$(ROOT)" && swift run -q DebugCLI $(ARGS)

log:
	@grep -E "$(FILTER)" "$(LOG)" | tail -$(N)

log-follow:
	tail -f "$(LOG)" | grep --line-buffered -E "$(FILTER)"

hooks:
	git -C "$(ROOT)" config core.hooksPath .githooks

issue:
	@test -n "$(NN)" -a -n "$(STATUS)" || { echo "Requires NN=<ticket-number-or-path> STATUS=<status>"; exit 1; }
	cd "$(ROOT)" && bash Scripts/issue-status "$(NN)" "$(STATUS)"
