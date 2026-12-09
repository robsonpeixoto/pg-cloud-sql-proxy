IMAGE ?= robsonpeixoto/pg-cloud-sql-proxy
TAG ?= latest

.PHONY: build
build:
	docker build --tag $(IMAGE):$(TAG) .
