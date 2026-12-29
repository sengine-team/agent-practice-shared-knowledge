"""Checked reads of one tool call's JSON arguments."""

from __future__ import annotations

from dataclasses import dataclass
from typing import TYPE_CHECKING

if TYPE_CHECKING:
    from knowledge_mcp.protocol import Json


class BadArguments(ValueError):
    """The tool call's arguments do not fit the tool's schema."""


def _checked(key: str, value: str) -> str:
    if "\x00" in value:
        raise BadArguments(f"{key} must not contain a NUL character")
    return value


def no_dash(label: str, value: str) -> str:
    """Refuse a positional the CLI would read as an option. Option values are taken verbatim."""
    if value.startswith("-"):
        raise BadArguments(f"{label} must not start with '-'")
    return value


@dataclass(frozen=True)
class Arguments:
    values: dict[str, Json]

    def optional_str(self, key: str) -> str | None:
        value = self.values.get(key)
        if value is None:
            return None
        if not isinstance(value, str) or not value:
            raise BadArguments(f"{key} must be a non-empty string")
        return _checked(key, value)

    def required_str(self, key: str) -> str:
        value = self.optional_str(key)
        if value is None:
            raise BadArguments(f"{key} must be a non-empty string")
        return value

    def flag(self, key: str) -> bool:
        value = self.values.get(key)
        if value is None:
            return False
        if not isinstance(value, bool):
            raise BadArguments(f"{key} must be a boolean")
        return value

    def string_list(self, key: str) -> list[str]:
        value = self.values.get(key)
        if value is None:
            return []
        if not isinstance(value, list):
            raise BadArguments(f"{key} must be a list of strings")
        items: list[str] = []
        for item in value:
            if not isinstance(item, str) or not item:
                raise BadArguments(f"{key} must be a list of strings")
            items.append(_checked(key, item))
        return items

    def limit(self) -> str | None:
        value = self.values.get("limit")
        if value is None:
            return None
        if type(value) is not int or value < 0 or value > 999_999_999:
            raise BadArguments("limit must be an integer between 0 and 999999999")
        return str(value)

    def _scope(self) -> str | None:
        """Return an explicit typed scope and reject a mixed legacy selector."""
        scope = self.optional_str("scope")
        if scope is not None and self.optional_str("project") is not None:
            raise BadArguments("scope and project cannot be used together")
        return scope

    def read_scope(self) -> str | None:
        if (scope := self._scope()) is not None:
            return scope
        project = self.optional_str("project")
        return None if project is None else f"project:{project}"

    def _fact_project(self) -> str | None:
        """The fact's project. '.' is refused: the CLI would resolve it from this server's cwd."""
        project = self.optional_str("project")
        if project == ".":
            raise BadArguments(
                "project must be the repo's directory name, not '.': "
                "the MCP server's working folder need not be the agent's"
            )
        return project

    def fact_scope_options(self) -> list[str]:
        scope = self._scope()
        project = self._fact_project()
        no_scope = self.flag("no_scope")
        no_project = self.flag("no_project")
        selectors = (scope is not None, project is not None, no_scope, no_project)
        if sum(selectors) > 1:
            raise BadArguments(
                "scope, project, no_scope and no_project cannot be used together"
            )
        if scope is not None:
            return ["--scope", scope]
        if project is not None:
            return ["--scope", f"project:{project}"]
        if no_scope:
            return ["--no-scope"]
        if no_project:
            return ["--no-project"]
        return []
