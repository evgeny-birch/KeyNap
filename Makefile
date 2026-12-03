# KeyNap — build entry points.
DERIVED := build/DerivedData
APP     := $(DERIVED)/Build/Products/Debug/KeyNap.app

# Signing and bundle id: Local.mk (git-ignored, see Local.mk.example) sets DEVELOPMENT_TEAM. Without it, ad-hoc signing.
-include Local.mk
# Local.mk may also set KEYNAP_BUNDLE_PREFIX (reverse-DNS you own); default is the com.example placeholder.
SIGN := $(if $(DEVELOPMENT_TEAM),DEVELOPMENT_TEAM=$(DEVELOPMENT_TEAM),CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual) \
        $(if $(KEYNAP_BUNDLE_PREFIX),KEYNAP_BUNDLE_PREFIX=$(KEYNAP_BUNDLE_PREFIX))

.PHONY: build-release run-release generate build test-core test-app test-integration test run clean lint-core lint-selftest lint-app

generate:
	cd App && xcodegen generate --quiet

build: generate
	xcodebuild -project App/KeyNap.xcodeproj -scheme KeyNap -configuration Debug \
		-derivedDataPath $(DERIVED) $(SIGN) -quiet build

test-core: lint-core
	cd KeyNapCore && swift test

# No wall-clock APIs in core logic. lint-selftest proves the pattern catches each banned form.
# grep exit codes: 0 = match (fail), 1 = no match (pass), 2 = error (fail — never treated as a pass).
CORE_SRC    := KeyNapCore/Sources/KeyNapCore
WALLCLOCK_RE := \bDate\b|NSDate|CFAbsoluteTime|gettimeofday|CLOCK_REALTIME|\btime[[:space:]]*\(|mach_absolute_time|DispatchWallTime|timeIntervalSince1970|timeIntervalSinceReferenceDate|timespec_get|CFDateGet
lint-core: lint-selftest
	@mkdir -p build
	@test -d $(CORE_SRC) || { echo "lint-core: $(CORE_SRC) missing"; exit 1; }
	@grep -rnE '$(WALLCLOCK_RE)' $(CORE_SRC); rc=$$?; \
		if [ $$rc -eq 0 ]; then echo "lint-core: wall-clock API used in KeyNapCore"; exit 1; fi; \
		if [ $$rc -ne 1 ]; then echo "lint-core: grep failed (rc=$$rc)"; exit 1; fi
	@# Every clock_gettime call must name CLOCK_UPTIME_RAW (blocks raw clockid values, e.g. clockid_t(rawValue: 0)).
	@grep -rn 'clock_gettime' $(CORE_SRC) > build/lint-clock-calls.txt; rc=$$?; \
		if [ $$rc -gt 1 ]; then echo "lint-core: grep failed (rc=$$rc)"; exit 1; fi; \
		grep -v 'CLOCK_UPTIME_RAW' build/lint-clock-calls.txt; rc=$$?; \
		if [ $$rc -eq 0 ]; then echo "lint-core: clock_gettime without CLOCK_UPTIME_RAW"; exit 1; fi; \
		if [ $$rc -ne 1 ]; then echo "lint-core: grep failed (rc=$$rc)"; exit 1; fi

lint-selftest:
	@mkdir -p build
	@printf '%s\n' 'Date()' 'Date.now' 'Date.init()' 'NSDate()' 'CFAbsoluteTimeGetCurrent()' 'CFAbsoluteTime(1)' \
		'gettimeofday(&tv, nil)' 'clock_gettime_nsec_np(CLOCK_REALTIME)' 'time(nil)' 'DispatchWallTime.now()' \
		'x.timeIntervalSince1970' 'x.timeIntervalSinceReferenceDate' 'time (nil)' 'timespec_get(&ts, TIME_UTC)' \
		'CFDateGetAbsoluteTime(d)' > build/lint-probe.txt
	@hits=$$(grep -cE '$(WALLCLOCK_RE)' build/lint-probe.txt); rc=$$?; \
		if [ $$rc -gt 1 ]; then echo "lint-selftest: grep failed (rc=$$rc)"; exit 1; fi; \
		if [ "$$hits" != "15" ]; then echo "lint-selftest: pattern caught '$$hits'/15 probes"; exit 1; fi
	@printf '%s\n' 'clock_gettime_nsec_np(CLOCK_UPTIME_RAW)' 'let update = 1' 'deadlineNanos' > build/lint-clean.txt
	@grep -qE '$(WALLCLOCK_RE)' build/lint-clean.txt; rc=$$?; \
		if [ $$rc -ne 1 ]; then echo "lint-selftest: clean probe rc=$$rc (want 1)"; exit 1; fi
	@printf '%s\n' 'clock_gettime_nsec_np(clockid_t(rawValue: 0))' 'clock_gettime_nsec_np(CLOCK_UPTIME_RAW)' > build/lint-clock.txt
	@grep 'clock_gettime' build/lint-clock.txt > build/lint-clock-calls-probe.txt; rc=$$?; \
		if [ $$rc -gt 1 ]; then echo "lint-selftest: grep failed (rc=$$rc)"; exit 1; fi; \
		hits=$$(grep -vc 'CLOCK_UPTIME_RAW' build/lint-clock-calls-probe.txt); rc=$$?; \
		if [ $$rc -gt 1 ]; then echo "lint-selftest: grep failed (rc=$$rc)"; exit 1; fi; \
		if [ "$$hits" != "1" ]; then echo "lint-selftest: clockid rule caught '$$hits'/1"; exit 1; fi

# Any NSEvent API off the main thread can crash (HIToolbox asserts main) — banned in the input layer.
# Matches code uses (NSEvent( / NSEvent. / NSEvent (…), not prose in comments.
NSEVENT_RE := ^[^/]*\bNSEvent[[:space:]]*[.(]
lint-app:
	@grep -rnE '$(NSEVENT_RE)' App/KeyNap/Input; rc=$$?; \
		if [ $$rc -eq 0 ]; then echo "lint-app: NSEvent API in the event-tap layer"; exit 1; fi; \
		if [ $$rc -ne 1 ]; then echo "lint-app: grep failed (rc=$$rc)"; exit 1; fi
	@for p in 'let e = NSEvent(cgEvent: x)' 'let e = NSEvent.init(cgEvent: x)' 'x = NSEvent (cgEvent: y)' 'NSEvent.otherEvent(with: t)'; do \
		printf '%s\n' "$$p" | grep -qE '$(NSEVENT_RE)' || { echo "lint-app self-test: missed probe: $$p"; exit 1; }; done
	@printf '%s\n' '/// never build an NSEvent( here' | grep -qE '$(NSEVENT_RE)' && { echo "lint-app self-test: comment flagged"; exit 1; }; \
		echo "lint-app: OK" 

# App-layer unit tests: no permissions required.
test-app: lint-app generate
	xcodebuild -project App/KeyNap.xcodeproj -scheme KeyNap -configuration Debug \
		-derivedDataPath $(DERIVED) $(SIGN) -quiet test

# Event-tap integration tests: the test host needs Accessibility. Fails loudly without it.
test-integration: generate
	xcodebuild -project App/KeyNap.xcodeproj -scheme KeyNapIntegration -configuration Debug \
		-derivedDataPath $(DERIVED) $(SIGN) -quiet test

# Full gate. test-integration needs Accessibility for KeyNap.app and FAILS loudly without it.
test: test-core test-app test-integration

run: build
	open $(APP)

# Release build: no DEBUG test hooks (verified by strings check). Use this for everyday use.
RELEASE_APP := $(DERIVED)/Build/Products/Release/KeyNap.app
build-release: generate
	xcodebuild -project App/KeyNap.xcodeproj -scheme KeyNap -configuration Release \
		-derivedDataPath $(DERIVED) $(SIGN) -quiet build
	@n=$$(strings $(RELEASE_APP)/Contents/MacOS/KeyNap | grep -c KEYNAP_DEBUG); \
		if [ "$$n" != "0" ]; then echo "build-release: DEBUG hooks found in Release ($$n)"; exit 1; fi; \
		echo "build-release: OK, no DEBUG hooks"

run-release: build-release
	open $(RELEASE_APP)

clean:
	rm -rf build App/KeyNap.xcodeproj
