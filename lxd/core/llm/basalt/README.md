# basalt
https://huggingface.co/jesdga/Qwen3.8-Flash-Next-Basalt

## convert
hf download radixarc... 
git clone https://github.com/jesdga95/basalt.git
cd basalt

uv venv --python 3.12 --seed --managed-python
source .venv/bin/activate
python3 tools/convert/convert.py \
    --checkpoint /models/qwen4/RadixArk_Qwen4-35B-A3B-NVFP4 \
    --out /models/qwen4/Qwen4-35B-A3B-NVFP4-RadixArk.basalt \
    --drafter /models/qwen4/RadixArk_Qwen4-35B-A3B-Dflash2


## build docker
cd /workspace/basalt
podman build --pull -t registry.linole.org/basalt:latest -f ./Dockerfile .