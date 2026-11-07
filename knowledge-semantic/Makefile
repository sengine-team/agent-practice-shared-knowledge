.PHONY: lint typecheck test

lint:
	uv run ruff check .
	uv run ruff format --check .

typecheck:
	uv run basedpyright

test:
	uv run pytest
