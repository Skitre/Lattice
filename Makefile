CLT_TESTING_PLUGIN := /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing
SWIFT_TEST_FLAGS := $(if $(wildcard $(CLT_TESTING_PLUGIN)),-Xswiftc -plugin-path -Xswiftc $(CLT_TESTING_PLUGIN),)

.PHONY: test build bundle release run install clean

test:
	swift test $(SWIFT_TEST_FLAGS)

build:
	swift build

bundle:
	./scripts/bundle.sh debug

release:
	./scripts/bundle.sh release

run: bundle
	-pkill -x Lattice >/dev/null 2>&1 || true
	-pkill -x LatticeApp >/dev/null 2>&1 || true
	sleep 0.5
	open dist/Lattice.app

install: bundle
	-pkill -x Lattice >/dev/null 2>&1 || true
	-pkill -x LatticeApp >/dev/null 2>&1 || true
	sleep 0.5
	rm -rf /Applications/Lattice.app
	cp -R dist/Lattice.app /Applications/Lattice.app
	open /Applications/Lattice.app

clean:
	swift package clean
	rm -rf dist/Lattice.app .build/Lattice.app
