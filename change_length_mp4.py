import subprocess
import imageio_ffmpeg

FFMPEG = imageio_ffmpeg.get_ffmpeg_exe()

def trim_video(input_path, output_path, start_time, duration=None, end_time=None):
    cmd = [FFMPEG, "-y", "-i", input_path, "-ss", str(start_time)]
    if duration is not None:
        cmd += ["-t", str(duration)]
    elif end_time is not None:
        cmd += ["-to", str(end_time)]
    cmd += ["-c", "copy", output_path]
    subprocess.run(cmd, check=True)

# at 00:00:10 for 30 seconds
trim_video("input.mp4", "output.mp4", "00:00:10", duration=30)