#!/usr/bin/env python3
import argparse
import json
import os
import shutil
import sys
import tempfile
from datetime import datetime
from pathlib import Path


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--config", required=True, type=Path)
    parser.add_argument("--endpoint", required=True)
    args = parser.parse_args()

    try:
        response = json.load(sys.stdin)
    except json.JSONDecodeError as error:
        raise SystemExit(f"Could not parse Hermes model list: {error}") from error

    if not isinstance(response, dict) or not isinstance(response.get("data"), list):
        raise SystemExit("Hermes returned an unexpected model-list format; VS Code configuration was not changed.")
    model_ids = [
        model.get("id")
        for model in response["data"]
        if isinstance(model, dict) and isinstance(model.get("id"), str)
    ]
    if not model_ids:
        raise SystemExit("Hermes returned no model IDs; VS Code configuration was not changed.")

    args.config.parent.mkdir(parents=True, exist_ok=True)
    providers = []
    original_mode = 0o600
    if args.config.exists():
        original_mode = args.config.stat().st_mode & 0o777
        try:
            with args.config.open(encoding="utf-8") as config_file:
                providers = json.load(config_file)
        except (OSError, json.JSONDecodeError) as error:
            raise SystemExit(f"Could not read {args.config}; it was left unchanged: {error}") from error
        if not isinstance(providers, list):
            raise SystemExit(f"{args.config} must contain a JSON array; it was left unchanged.")

    provider = next(
        (
            item
            for item in providers
            if isinstance(item, dict)
            and item.get("name") == "Hermes (Ollama)"
            and item.get("vendor") == "customendpoint"
        ),
        None,
    )
    if provider is None:
        provider = {
            "name": "Hermes (Ollama)",
            "vendor": "customendpoint",
            "apiKey": "${input:hermesApiKey}",
            "apiType": "chat-completions",
            "models": [],
        }
        providers.append(provider)

    provider["apiKey"] = "${input:hermesApiKey}"
    provider["apiType"] = "chat-completions"
    existing_models = provider.setdefault("models", [])
    if not isinstance(existing_models, list):
        raise SystemExit("The existing Hermes model group has an invalid models value; it was left unchanged.")

    models_by_id = {
        model.get("id"): model
        for model in existing_models
        if isinstance(model, dict) and isinstance(model.get("id"), str)
    }
    for model_id in model_ids:
        model = models_by_id.get(model_id)
        if model is None:
            model = {"id": model_id, "name": model_id}
            existing_models.append(model)
            models_by_id[model_id] = model
        model.update(
            {
                "name": model_id,
                "url": args.endpoint,
                "toolCalling": True,
                "maxInputTokens": 57344,
                "maxOutputTokens": 8192,
            }
        )

    if args.config.exists():
        backup = args.config.with_name(
            f"{args.config.name}.backup.{datetime.now().strftime('%Y%m%d%H%M%S')}"
        )
        shutil.copy2(args.config, backup)

    temp_path = None
    try:
        with tempfile.NamedTemporaryFile(
            mode="w",
            encoding="utf-8",
            dir=args.config.parent,
            prefix=f".{args.config.name}.",
            delete=False,
        ) as temp_file:
            temp_path = Path(temp_file.name)
            json.dump(providers, temp_file, indent=2)
            temp_file.write("\n")
        os.chmod(temp_path, original_mode)
        os.replace(temp_path, args.config)
    finally:
        if temp_path is not None and temp_path.exists():
            temp_path.unlink()

    print(f"Added {len(model_ids)} Hermes model(s) to {args.config}.")
    print("VS Code will request the API key when the model is first used.")


if __name__ == "__main__":
    main()
