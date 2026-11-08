# Travel Location Extractor: developer commands (phase 1: core package + CLI)
#
#   make test        run all TLECore tests
#   make cli         build the release `tle` binary (TLECore/.build/release/tle)
#   make reference   export the Python app's cache to reference.json for `tle compare`

PKG := TLECore
TLE := $(PKG)/.build/release/tle

.PHONY: test build cli reference clean

test:
	cd $(PKG) && swift test

build:
	cd $(PKG) && swift build

cli:
	cd $(PKG) && swift build -c release --product tle
	@echo "Built $(TLE)"

reference:
	python3 Scripts/export_reference.py --output reference.json

clean:
	rm -rf $(PKG)/.build
