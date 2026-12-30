"""Example: an OpenAI Agents SDK agent with dinomem memory tools.

Requires: pip install openai-agents, OPENAI_API_KEY set, and this package
installed by adapters/openai-agents-sdk/install.sh (config next to it).
Run from the project root:  python3 -m dinomem_openai_agents.example_agent
"""
from agents import Agent, Runner

from dinomem_openai_agents import DINOMEM_INSTRUCTIONS, DinomemHooks, make_tools


def main() -> None:
    agent = Agent(
        name="dinomem-assistant",
        instructions=DINOMEM_INSTRUCTIONS,
        # owner=True only because this example runs for the corpus owner.
        # In a multi-user app, derive this from your auth/session and pass
        # owner=False (no corpus tools) for everyone else.
        tools=make_tools(owner=True),
    )
    result = Runner.run_sync(
        agent,
        "What do you remember about my current projects? Check open notes first.",
        hooks=DinomemHooks(owner=True),
    )
    print(result.final_output)


if __name__ == "__main__":
    main()
