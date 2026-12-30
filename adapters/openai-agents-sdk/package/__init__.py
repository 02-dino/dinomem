"""dinomem integration for the OpenAI Agents SDK (Python).

    from agents import Agent, Runner
    from dinomem_openai_agents import DINOMEM_INSTRUCTIONS, DinomemHooks, make_tools

    agent = Agent(
        name="assistant",
        instructions=DINOMEM_INSTRUCTIONS,
        tools=make_tools(owner=True),   # owner sessions only
    )
    result = Runner.run_sync(agent, "...", hooks=DinomemHooks(owner=True))
"""
from .tools import (
    DINOMEM_INSTRUCTIONS,
    DinomemHooks,
    DinomemMemory,
    load_config,
    make_tools,
)

__all__ = [
    "DINOMEM_INSTRUCTIONS",
    "DinomemHooks",
    "DinomemMemory",
    "load_config",
    "make_tools",
]
