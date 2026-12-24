#!/usr/bin/env python3
"""從 LiteLLM 的公開價格表產生 AspaceI 內建的模型價格（只取 Claude 與 GPT）。

App 執行時會自己更新價格表，內建這份是第一次開啟與離線時的底稿，發版前重跑一次即可。
轉換規則與 `Sources/AspaceI/Services/LiteLLMPriceParser.swift` 相同，改一邊要一起改。

用法：python3 dev-only/usage-stats/update-pricing.py
輸出：Sources/AspaceI/Resources/Pricing/model-prices.json
價格單位：每個 token 的美元。說明見 dev-only/usage-stats/overview.md「費用」。
"""
import datetime
import gzip
import json
import os
import re
import urllib.request

SOURCE = "https://raw.githubusercontent.com/BerriAI/litellm/main/model_prices_and_context_window.json"
OUTPUT = os.path.join(os.path.dirname(__file__), "../../Sources/AspaceI/Resources/Pricing/model-prices.json")


# 超過每百萬 token 一千美元不是合理的牌價，視為來源填錯單位。
MAXIMUM_PRICE = 1e-3


def is_price(value):
    return isinstance(value, (int, float)) and 0 <= value <= MAXIMUM_PRICE


def price(entry):
    result = {}
    for key, name in [
        ("input_cost_per_token", "input"),
        ("output_cost_per_token", "output"),
        ("cache_read_input_token_cost", "cacheRead"),
        ("cache_creation_input_token_cost", "cacheWrite"),
        ("cache_creation_input_token_cost_above_1hr", "cacheWrite1h"),
    ]:
        if is_price(entry.get(key)):
            result[name] = entry[key]
    # 長上下文：整個請求超過門檻就全部改用較高的價格（GPT 為 272k、Haiku 5.5 為 100k）。
    matches = (re.fullmatch(r"input_cost_per_token_above_(\d+)k_tokens", key) for key in entry)
    thresholds = [int(match.group(1)) for match in matches if match]
    if thresholds:
        threshold = min(thresholds)
        result["threshold"] = threshold * 1000
        for field, name in [("input_cost_per_token", "inputAbove"), ("output_cost_per_token", "outputAbove"),
                            ("cache_read_input_token_cost", "cacheReadAbove"), ("cache_creation_input_token_cost", "cacheWriteAbove"),
                            ("cache_creation_input_token_cost_above_1hr", "cacheWrite1hAbove")]:
            value = entry.get(f"{field}_above_{threshold}k_tokens")
            if is_price(value):
                result[name] = value
    return result if "input" in result and "output" in result else None


def main():
    request = urllib.request.Request(SOURCE, headers={"Accept-Encoding": "gzip"})
    with urllib.request.urlopen(request, timeout=60) as response:
        body = response.read()
        if response.headers.get("Content-Encoding") == "gzip":
            body = gzip.decompress(body)
    data = json.loads(body)
    models = {}
    for key, entry in data.items():
        if not isinstance(entry, dict):
            continue
        name = key.removeprefix("chatgpt/")
        if "/" in name or not (name.startswith("claude-") or name.startswith("gpt-")):
            continue
        # 沒有前綴的版本優先；只有 chatgpt/ 版本的（例如 gpt-5.3-codex-spark）才用它。
        if name in models and key.startswith("chatgpt/"):
            continue
        value = price(entry)
        if value:
            models[name] = value
    table = {
        "source": SOURCE,
        "fetchedAt": datetime.date.today().isoformat(),
        "models": dict(sorted(models.items())),
    }
    with open(OUTPUT, "w") as file:
        json.dump(table, file, indent=1, sort_keys=False)
        file.write("\n")
    print(f"{len(models)} 個模型 → {os.path.normpath(OUTPUT)}")


if __name__ == "__main__":
    main()
