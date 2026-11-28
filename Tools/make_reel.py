#!/usr/bin/env python3
"""Builds a promo reel: voiceover, scene timing, frames, chiptune bed, sound effects, mix.

  make_reel.py [original|news|pov|all]      default: original → dist/agent-cats-reel.mp4

Voice: Kokoro, a local neural TTS (run Tools/setup-voice.sh once); REEL_VOICE overrides the variant's
Kokoro voice (af_heart, af_bella, am_michael, bf_emma, …). Without Kokoro it falls back to macOS `say`.
To use your own recordings, put 0.wav … 7.wav (or .mp3/.m4a/.aiff) in a folder and set REEL_VO_DIR.
"""
import json, os, shutil, subprocess, sys, tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
os.chdir(ROOT)

# (spoken line, on-screen caption). Each line opens a scene of the storyboard in Tools/Reel/main.swift.
# hook: "classic" (caption + red timer), "news" (breaking-news headline), "pov" (POV headline + timer).
VARIANTS = {
    "original": dict(
        out="agent-cats-reel.mp4", hook="classic", voice="af_heart", speed=1.08, key=0,
        lines=[
            ("My AI agent waited forty-seven minutes for me to click yes.", "My AI agent waited 47 minutes for me to click YES"),
            ("So I turned them all into cats.", "So I turned them all into cats"),
            ("Every Claude Code session gets a cat in my menu bar.", "Every Claude Code session gets a cat in my menu bar"),
            ("When one needs me, it asks. In plain English.", "When one needs me, it asks in plain English"),
            ("One click. Back to work.", "One click. Back to work."),
            ("Questions? Answer right from the bubble.", "Questions? Answer right from the bubble"),
            ("Then it tells me what it actually got done.", "Then it tells me what it actually got done"),
            ("Agent Cats. The link is in the caption.", "Agent Cats. Link in the caption."),
        ]),
    "news": dict(
        out="agent-cats-reel-news.mp4", hook="news", voice="af_bella", speed=1.12, key=2,
        lines=[
            ("A new app just came out that lets you turn your Claude into cats?!", "A NEW APP JUST CAME OUT THAT LETS YOU TURN YOUR CLAUDE INTO CATS!?"),
            ("Like, actual cats. Watch.", "Like, actual cats. Watch."),
            ("Every Claude Code session becomes a little cat in your menu bar.", "Every Claude Code session becomes a cat in your menu bar"),
            ("Need permission? It just asks you, in plain English.", "Need permission? It just asks you"),
            ("One click, and it's back to work.", "One click and it's back to work"),
            ("It even asks you questions, right in the bubble.", "It even asks you questions right in the bubble"),
            ("And when it's done, it tells you exactly what it did.", "And when it's done, it tells you exactly what it did"),
            ("It's called Agent Cats. Link's in the caption.", "It's called Agent Cats. Link in the caption."),
        ]),
    "pov": dict(
        out="agent-cats-reel-pov.mp4", hook="pov", voice="af_heart", speed=1.12, key=-3,
        lines=[
            ("P.O.V. You've got five Claude agents running, and every single one is waiting on you.", "POV: 5 CLAUDE AGENTS RUNNING AND EVERY SINGLE ONE IS WAITING ON YOU"),
            ("Not anymore.", "Not anymore."),
            ("Now they all live in my menu bar, as cats.", "Now they all live in my menu bar as cats"),
            ("The second one needs me, it taps me on the shoulder.", "The second one needs me, it taps me"),
            ("Approve. Done.", "Approve. Done."),
            ("I answer their questions without even opening a terminal.", "I answer their questions without opening a terminal"),
            ("And I get a recap of everything they shipped.", "And I get a recap of everything they shipped"),
            ("Agent Cats. It's free. Link's in the caption.", "Agent Cats. It's free. Link in the caption."),
        ]),
}
GAP = [0.3, 0.25, 0.25, 0.1, 0.25, 0.25, 0.25]      # pause after each line
MIN_SCENE = [2.4, 2.0, 2.5, 2.0, 1.4, 2.3, 2.6]     # room for the visuals to land
TTS_HOME = Path(os.environ.get("AGENTCATS_TTS_HOME", Path.home() / ".cache" / "agentcats-tts"))
SR = 48000


def run(*cmd, **kw):
    subprocess.run([str(c) for c in cmd], check=True, **kw)


def duration(path):
    out = subprocess.run(["ffprobe", "-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", str(path)],
                         check=True, capture_output=True, text=True).stdout
    return float(out.strip())


def synth(path, expr, dur, post=None):
    af = ["-af", post] if post else []
    run("ffmpeg", "-loglevel", "error", "-y", "-f", "lavfi", "-i", f"aevalsrc=exprs='{expr}':d={dur}:s={SR}", *af,
        "-ac", "1", path)


def kokoro_ready():
    return (TTS_HOME / ".venv" / "bin" / "python").exists() and (TTS_HOME / "kokoro-v1.0.onnx").exists()


def voiceover(work, v):
    vo_dir = os.environ.get("REEL_VO_DIR")
    raws = []
    if vo_dir:
        for i, (spoken, _) in enumerate(v["lines"]):
            raw = next((p for p in (Path(vo_dir) / f"{i}{ext}" for ext in (".wav", ".mp3", ".m4a", ".aiff")) if p.exists()), None)
            if raw is None:
                sys.exit(f"REEL_VO_DIR is missing line {i}: {spoken!r}")
            raws.append(raw)
    elif kokoro_ready():
        voice = os.environ.get("REEL_VOICE", v["voice"])
        print(f"    kokoro voice {voice}")
        raws = [work / f"tts{i}.wav" for i in range(len(v["lines"]))]
        job = {"voice": voice, "speed": v["speed"], "lines": [[spoken, str(r)] for (spoken, _), r in zip(v["lines"], raws)]}
        (work / "tts.json").write_text(json.dumps(job))
        run(TTS_HOME / ".venv" / "bin" / "python", "-I", ROOT / "Tools" / "kokoro_tts.py", work / "tts.json")
    else:
        voice = os.environ.get("REEL_VOICE", "Samantha")
        print(f"    Kokoro not set up (Tools/setup-voice.sh); falling back to `say -v {voice}`")
        for i, (spoken, _) in enumerate(v["lines"]):
            raws.append(work / f"say{i}.aiff")
            run("say", "-v", voice, "-r", "185", "-o", raws[-1], spoken)
    clips = []
    for i, raw in enumerate(raws):
        clip = work / f"vo{i}.wav"
        # Trim silence, tidy the low end, add presence and a little compression.
        run("ffmpeg", "-loglevel", "error", "-y", "-i", raw, "-af",
            "silenceremove=start_periods=1:start_threshold=-45dB,areverse,"
            "silenceremove=start_periods=1:start_threshold=-45dB,areverse,"
            "highpass=f=90,equalizer=f=3200:width_type=o:width=2:g=3,"
            "acompressor=threshold=-18dB:ratio=3:attack=5:release=80",
            "-ar", SR, "-ac", "1", clip)
        clips.append((clip, duration(clip)))
    return clips


def timeline(clips, v):
    lines, t = [], 0.15
    for i, ((_, cap), (_, d)) in enumerate(zip(v["lines"], clips)):
        lines.append({"caption": cap, "start": round(t, 3), "end": round(t + d, 3)})
        if i < len(GAP):
            t += max(d + GAP[i], MIN_SCENE[i])
    total = lines[-1]["start"] + max(clips[-1][1] + 1.3, 2.8)
    return {"lines": lines, "duration": round(total, 3), "hook": v["hook"]}


def sound_bank(work, tl, key=0):
    fx = {
        "pop": ("0.6*sin(2*PI*(380*t+3200*t*t))*exp(-28*t)", 0.15, None),
        "click": ("0.7*(random(0)*2-1)*exp(-260*t)+0.5*sin(2*PI*2400*t)*exp(-140*t)", 0.06, None),
        "whoosh": ("0.55*(random(0)*2-1)*pow(sin(PI*t/0.45),2)", 0.45, "highpass=f=500,lowpass=f=3500"),
        "poof": ("0.45*(random(0)*2-1)*exp(-14*t)+0.6*sin(2*PI*(170-220*t)*t)*exp(-11*t)", 0.32, "lowpass=f=2600"),
        "chime": ("0.3*(sin(2*PI*1318.5*t)+0.8*gte(t,0.09)*sin(2*PI*1975.5*t))*exp(-4.5*t)", 1.0, None),
        "alert": ("0.28*sin(2*PI*880*t)*(lt(t,0.07)+gte(t,0.12)*lt(t,0.19))", 0.22, None),
        "glitch": ("0.45*(random(0)*2-1)*lt(mod(t,0.03),0.016)+0.25*sgn(sin(2*PI*90*t))*lt(t,0.12)", 0.2, "lowpass=f=6000"),
        "notify": ("0.28*(sin(2*PI*1046.5*t)*lt(t,0.11)+gte(t,0.1)*sin(2*PI*1568*t))*exp(-6*t)", 0.6, None),
        "roll": ("0.3*(random(0)*2-1)*exp(-260*mod(t,0.045))*lt(t,0.7)", 0.75, "highpass=f=1800"),
        "thud": ("0.9*sin(2*PI*(95-70*t)*t)*exp(-13*t)", 0.35, "lowpass=f=400"),
        # A breaking-news sting: a rising sweep into a bright brassy stab.
        "sting": ("0.25*(random(0)*2-1)*pow(t/0.35,3)*lt(t,0.35)+gte(t,0.35)*0.42*(sgn(sin(2*PI*587.3*t))+0.8*sgn(sin(2*PI*880*t))+0.6*sgn(sin(2*PI*1174.7*t)))*exp(-5*(t-0.35))", 1.2, "lowpass=f=4500,highpass=f=120"),
        "bell": ("0.26*(sin(2*PI*2093*t)+0.6*sin(2*PI*2637*t)+0.35*sin(2*PI*3136*t)+0.2*sin(2*PI*4186*t))*exp(-3.2*t)*(1+0.25*sin(2*PI*8*t))", 1.5, None),
        # A synthesized "mrrow?": a gliding voice with harmonics.
        "meow": ("st(0,2*PI*(520*t+460*0.6/PI*(1-cos(PI*t/0.6))+6*sin(2*PI*7*t)/(2*PI*7)));"
                 "0.33*pow(sin(PI*t/0.6),0.7)*(sin(ld(0))+0.55*sin(2*ld(0))+0.3*sin(3*ld(0))+0.15*sin(4*ld(0)))",
                 0.6, "lowpass=f=3800,equalizer=f=1200:width_type=o:width=1.5:g=4"),
    }
    paths = {}
    for name, (expr, d, post) in fx.items():
        paths[name] = work / f"fx_{name}.wav"
        synth(paths[name], expr, d, post)

    # Tense clock ticks under the hook, then a chiptune loop (I–vi–IV–V at 120 bpm) from the poof.
    hook_end = tl["lines"][1]["start"] + 0.3
    synth(work / "ticks.wav", "0.35*(random(0)*2-1)*exp(-320*mod(t,0.25))", round(hook_end, 3), "highpass=f=2500")
    music_len = round(tl["duration"] - hook_end, 3)
    root = "st(1,-3*eq(mod(floor(t/2),4),1)-7*eq(mod(floor(t/2),4),2)-5*eq(mod(floor(t/2),4),3));"
    third = "st(2,4-eq(mod(floor(t/2),4),1));"
    step = "st(3,mod(floor(t*8),8));"
    arp = "st(4,ld(1)+ld(2)*(eq(ld(3),1)+eq(ld(3),5))+7*(eq(ld(3),2)+eq(ld(3),4)+eq(ld(3),7))+12*eq(ld(3),3));"
    lead = "0.16*sgn(sin(2*PI*523.25*pow(2,ld(4)/12)*t))*exp(-9*mod(t,0.125))"
    bass = "0.32*(sin(2*PI*130.81*pow(2,ld(1)/12)*t)+0.3*sin(4*PI*130.81*pow(2,ld(1)/12)*t))*exp(-3*mod(t,0.5))"
    kick = "0.5*sin(2*PI*(48+110*exp(-28*mod(t,0.5)))*mod(t,0.5))*exp(-10*mod(t,0.5))"
    hat = "0.08*(random(0)*2-1)*exp(-70*mod(t+0.25,0.5))"
    shift = 2 ** (key / 12)
    lead = lead.replace("523.25", f"{523.25 * shift:.2f}"); bass = bass.replace("130.81", f"{130.81 * shift:.2f}")
    synth(work / "music.wav", root + third + step + arp + f"{lead}+{bass}+{kick}+{hat}", music_len,
          f"lowpass=f=5000,afade=t=in:d=0.05,afade=t=out:st={max(0, music_len - 0.8)}:d=0.8")
    return paths, hook_end


def mix(work, clips, tl, cues, paths, hook_end):
    inputs, chains, vo_labels, fx_labels = [], [], [], []
    def add(path):
        inputs.extend(["-i", str(path)]); return len(inputs) // 2 - 1
    for i, (clip, _) in enumerate(clips):
        ms = int(tl["lines"][i]["start"] * 1000)
        k = add(clip); chains.append(f"[{k}]adelay={ms}|{ms}[v{i}]"); vo_labels.append(f"[v{i}]")
    for j, c in enumerate(cues):
        ms = int(c["t"] * 1000)
        k = add(paths[c["name"]]); chains.append(f"[{k}]volume={c['gain'] * 0.8:.2f},adelay={ms}|{ms}[f{j}]"); fx_labels.append(f"[f{j}]")
    k = add(work / "ticks.wav"); fx_labels.append(f"[{k}]")
    km = add(work / "music.wav")
    dms = int(hook_end * 1000)
    chains += [
        f"{''.join(vo_labels)}amix=inputs={len(vo_labels)}:normalize=0,apad,asplit[vo][key]",
        f"[{km}]volume=0.55,adelay={dms}|{dms}[mus]",
        "[mus][key]sidechaincompress=threshold=0.02:ratio=8:attack=15:release=350:makeup=1[bed]",
        f"{''.join(fx_labels)}amix=inputs={len(fx_labels)}:normalize=0[fx]",
        f"[vo][bed][fx]amix=inputs=3:duration=first:normalize=0,apad,atrim=0:{tl['duration']},loudnorm=I=-14:TP=-1.5:LRA=11[out]",
    ]
    out = work / "mix.m4a"
    run("ffmpeg", "-loglevel", "error", "-y", *inputs, "-filter_complex", ";".join(chains), "-map", "[out]",
        "-ar", SR, "-c:a", "aac", "-b:a", "192k", out)
    return out


def build(name):
    v = VARIANTS[name]
    work = Path(tempfile.mkdtemp(prefix="agentcats-reel."))
    try:
        print(f"== {name} → dist/{v['out']}")
        print("1/5 voiceover"); clips = voiceover(work, v)
        tl = timeline(clips, v); (work / "timeline.json").write_text(json.dumps(tl, indent=2))
        print(f"    {tl['duration']:.1f}s, lines at " + ", ".join(f"{l['start']:.1f}" for l in tl["lines"]))
        print("2/5 compiling renderer")
        app_sources = [p for p in sorted(Path("Sources/App").glob("*.swift")) if p.name != "main.swift"]
        run("swiftc", "-O", "-swift-version", "5", "-target", "arm64-apple-macos14", "-o", work / "reel",
            *sorted(Path("Sources/Shared").glob("*.swift")), *sorted(Path("Sources/Core").glob("*.swift")),
            *app_sources, "Tools/Reel/main.swift")
        print("3/5 rendering frames")
        silent = work / "video.mp4"
        render = subprocess.Popen([str(work / "reel"), str(work / "timeline.json"), str(work / "frames")], stdout=subprocess.PIPE)
        subprocess.run(["ffmpeg", "-loglevel", "error", "-y", "-f", "rawvideo", "-pix_fmt", "rgba", "-s", "1080x1920", "-r", "30",
                        "-i", "-", "-c:v", "libx264", "-preset", "slow", "-crf", "17", "-pix_fmt", "yuv420p", str(silent)],
                       stdin=render.stdout, check=True)
        render.stdout.close()
        if render.wait() != 0:
            sys.exit("renderer failed")
        cues = json.loads((work / "frames" / "sfx.json").read_text())
        print("4/5 music, sound effects, mix"); paths, hook_end = sound_bank(work, tl, v["key"])
        audio = mix(work, clips, tl, cues, paths, hook_end)
        print("5/5 encoding")
        Path("dist").mkdir(exist_ok=True)
        run("ffmpeg", "-loglevel", "error", "-y", "-i", silent, "-i", audio, "-c:v", "copy", "-c:a", "copy", "-t", str(tl["duration"]),
            "-movflags", "+faststart", f"dist/{v['out']}")
        if os.environ.get("REEL_KEEP"):
            print(f"kept work files in {work}")
        print(f"dist/{v['out']}")
    finally:
        if not os.environ.get("REEL_KEEP"):
            shutil.rmtree(work, ignore_errors=True)


def main():
    for tool in ("ffmpeg", "ffprobe", "swiftc"):
        if not shutil.which(tool):
            sys.exit(f"{tool} is required (ffmpeg: brew install ffmpeg)")
    which = sys.argv[1] if len(sys.argv) > 1 else "original"
    if which != "all" and which not in VARIANTS:
        sys.exit(f"usage: make_reel.py [{'|'.join(VARIANTS)}|all]")
    for name in (VARIANTS if which == "all" else [which]):
        build(name)


if __name__ == "__main__":
    main()
