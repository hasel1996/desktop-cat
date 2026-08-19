#!/usr/bin/env python3
"""图生视频：用批准的正视头像生成 5 段连贯动作视频。

依赖: pip install requests
环境: ARK_API_KEY（BytePlus ModelArk 国际站）
     若存于 Keychain: export ARK_API_KEY="$(security find-generic-password -s <service> -w)"
其他 i2v 服务（fal/Runway 等）替换 submit/poll/download 即可，Prompt 骨架通用。
"""
import base64, json, mimetypes, os, sys, time
import requests

BASE = os.environ.get("ARK_BASE_URL", "https://ark.ap-southeast.bytepluses.com/api/v3")
MODEL = os.environ.get("SEEDANCE_MODEL", "dreamina-seedance-2-0-mini-260615")
GEN = os.path.join(os.path.dirname(os.path.abspath(__file__)), "video_gen")
FIRST = os.path.join(GEN, "first_center_white.png")  # 1024x1024 白底方图，主体占~80%贴底居中

# 通用约束：固定机位 + 白底稳定 + 只动头眼 → 抽帧后逐帧可抠、无漂移
COMMON = ("Fixed camera, no camera movement, no zoom. Plain solid pure white background stays pure white. "
          "Photorealistic pet bust portrait, head and shoulders only, stays centered, "
          "body does not move, only the head and eyes move. No text, no watermark.")

# 每个动作：过程描述 + reaching a clear X pose by the end + then holds still（保证末帧停稳可作姿态锚点）
ACTIONS = {
    "turn_left":  "The pet slowly turns its head to screen-left and its eyes track to screen-left, reaching a clear left-looking pose by the end, then holds still.",
    "turn_right": "The pet slowly turns its head to screen-right and its eyes track to screen-right, reaching a clear right-looking pose by the end, then holds still.",
    "look_up":    "The pet slowly tilts its head upward and its eyes look up, reaching a clear upward-looking pose by the end, then holds still.",
    "look_down":  "The pet slowly lowers its head and its eyes gaze downward, reaching a clear downward-gazing pose by the end, then holds still.",
    "fall_asleep":"The pet's eyelids grow heavy and slowly close completely, its head droops slightly, falling asleep peacefully by the end, then holds still with eyes fully closed.",
}

def api_key():
    k = os.environ.get("ARK_API_KEY")
    if not k: sys.exit("缺少 ARK_API_KEY")
    return k

def data_uri(path):
    mime = mimetypes.guess_type(path)[0] or "image/png"
    with open(path, "rb") as fh:
        return f"data:{mime};base64,{base64.b64encode(fh.read()).decode()}"

def submit(prompt, first_frame):
    # 注意：first_frame 模式与 reference_image 互斥，只传 first_frame
    content = [{"type": "text", "text": prompt},
               {"type": "image_url", "role": "first_frame", "image_url": {"url": data_uri(first_frame)}}]
    body = {"model": MODEL, "content": content, "resolution": "720p", "ratio": "1:1",
            "duration": 4, "watermark": False, "generate_audio": False,
            "return_last_frame": False, "camerafixed": True}
    r = requests.post(f"{BASE}/contents/generations/tasks",
                      headers={"Authorization": f"Bearer {api_key()}", "Content-Type": "application/json"},
                      json=body, timeout=120)
    if r.status_code >= 400: sys.exit(f"提交失败 {r.status_code}: {r.text[:500]}")
    return r.json()["id"]

def poll(tid, timeout=1800):
    start = time.time()
    while time.time() - start < timeout:
        r = requests.get(f"{BASE}/contents/generations/tasks/{tid}",
                         headers={"Authorization": f"Bearer {api_key()}"}, timeout=60)
        r.raise_for_status()
        d = r.json()
        s = d.get("status")
        if s == "succeeded": return d
        if s in ("failed", "cancelled"):
            sys.exit(f"任务 {tid} {s}: {json.dumps(d.get('error'), ensure_ascii=False)}")
        time.sleep(6)
    sys.exit(f"任务 {tid} 超时")

def download(url, dest):
    with requests.get(url, stream=True, timeout=300) as r:
        r.raise_for_status()
        with open(dest, "wb") as fh:
            for chunk in r.iter_content(1 << 16): fh.write(chunk)

def main():
    os.makedirs(GEN, exist_ok=True)
    for name, action in ACTIONS.items():  # mini 档并发=1，串行
        dest = os.path.join(GEN, f"{name}.mp4")
        if os.path.exists(dest):
            print(f"== {name} exists, skip"); continue
        print(f"== submit {name}")
        tid = submit(f"{action} {COMMON}", FIRST)
        print(f"   task {tid}")
        d = poll(tid)
        download(d["content"]["video_url"], dest)
        print(f"   saved {dest}")
    print("ALL_DONE")

if __name__ == "__main__":
    main()
