GODOT ?= godot
PORT ?= 8787
HA_URL ?= http://homeassistant.local:8123
HA_TOKEN ?=

.PHONY: help install proxy client import clean

help:
	@echo "make install   - install proxy dependencies"
	@echo "make proxy     - run the proxy (HA_URL, HA_TOKEN, PORT env vars)"
	@echo "make client    - run the Godot client"
	@echo "make import    - headless import (validates GDScript)"
	@echo "make clean     - remove Godot import cache"

install:
	cd proxy && npm install

proxy:
	@if [ -z "$(HA_TOKEN)" ]; then echo "Usage: make proxy HA_TOKEN=your_token [HA_URL=http://host:8123]"; exit 1; fi
	cd proxy && HA_URL="$(HA_URL)" HA_TOKEN="$(HA_TOKEN)" PORT="$(PORT)" node server.js

client:
	$(GODOT) --path client

import:
	$(GODOT) --headless --path client --import

clean:
	rm -rf client/.godot