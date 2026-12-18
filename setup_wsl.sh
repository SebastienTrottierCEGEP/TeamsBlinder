#!/usr/bin/env bash
set -euo pipefail

echo "=========================================="
echo "  Configuration de l'environnement WSL    "
echo "  Strands Agent SDK + Ollama (llama3.1)  "
echo "=========================================="

# 1. Vérification et configuration du support GPU NVIDIA (CUDA pour WSL2)
echo ""
echo "[1/5] Vérification et configuration du support GPU NVIDIA (CUDA)..."

# Dans WSL2, Windows monte les bibliothèques CUDA dans /usr/lib/wsl/lib
if [ -d "/usr/lib/wsl/lib" ]; then
    export PATH="$PATH:/usr/lib/wsl/lib"

    # Vérification et lien pour libcuda.so
    if [ -f "/usr/lib/wsl/lib/libcuda.so.1" ] && [ ! -e "/usr/lib/wsl/lib/libcuda.so" ]; then
        sudo ln -sf /usr/lib/wsl/lib/libcuda.so.1 /usr/lib/wsl/lib/libcuda.so 2>/dev/null || true
    fi

    # Création de la commande nvidia-smi si absente
    if ! command -v nvidia-smi &> /dev/null; then
        if [ -f "/usr/lib/wsl/lib/nvidia-smi" ]; then
            sudo ln -sf /usr/lib/wsl/lib/nvidia-smi /usr/local/bin/nvidia-smi
        elif command -v nvidia-smi.exe &> /dev/null; then
            sudo tee /usr/local/bin/nvidia-smi > /dev/null << 'EOF'
#!/bin/sh
exec nvidia-smi.exe "$@"
EOF
            sudo chmod +x /usr/local/bin/nvidia-smi
        elif [ -f "/mnt/c/Windows/System32/nvidia-smi.exe" ]; then
            sudo tee /usr/local/bin/nvidia-smi > /dev/null << 'EOF'
#!/bin/sh
exec /mnt/c/Windows/System32/nvidia-smi.exe "$@"
EOF
            sudo chmod +x /usr/local/bin/nvidia-smi
        fi
    fi

    # Enregistrement des librairies CUDA pour le chargeur dynamique (ldconfig)
    if [ ! -f "/etc/ld.so.conf.d/ld.wsl.conf" ] || ! grep -q "/usr/lib/wsl/lib" /etc/ld.so.conf.d/ld.wsl.conf 2>/dev/null; then
        echo "/usr/lib/wsl/lib" | sudo tee /etc/ld.so.conf.d/ld.wsl.conf > /dev/null
        sudo ldconfig
    fi
fi

# Détermination de la commande nvidia-smi à utiliser
GPU_CMD=""
if command -v nvidia-smi &> /dev/null; then
    GPU_CMD="nvidia-smi"
elif command -v nvidia-smi.exe &> /dev/null; then
    GPU_CMD="nvidia-smi.exe"
elif [ -f "/mnt/c/Windows/System32/nvidia-smi.exe" ]; then
    GPU_CMD="/mnt/c/Windows/System32/nvidia-smi.exe"
fi

if [ -n "$GPU_CMD" ]; then
    echo "✔ GPU NVIDIA détecté avec succès via WSL2 :"
    GPU_INFO=$($GPU_CMD --query-gpu=name,memory.total --format=csv,noheader 2>/dev/null || true)
    if [ -n "$GPU_INFO" ]; then
        while IFS=',' read -r GPU_NAME GPU_VRAM; do
            GPU_NAME_CLEAN="$(echo "${GPU_NAME:-}" | xargs)"
            GPU_VRAM_CLEAN="$(echo "${GPU_VRAM:-}" | xargs)"
            echo "   • Carte vidéo : $GPU_NAME_CLEAN"
            echo "   • VRAM totale : $GPU_VRAM_CLEAN"
        done <<< "$GPU_INFO"
    else
        $GPU_CMD
    fi
elif [ -f "/usr/lib/wsl/lib/libcuda.so.1" ]; then
    echo "✔ Bibliothèque CUDA (/usr/lib/wsl/lib/libcuda.so.1) détectée !"
    echo "  Ollama pourra utiliser l'accélération GPU CUDA."
else
    echo "⚠ Commande 'nvidia-smi' non détectée."
    if [ ! -e "/dev/dxg" ]; then
        echo "  Notice : Le pont DirectX / GPU (/dev/dxg) n'est pas présent dans WSL2."
        echo "  Pour l'activer, exécutez sous Windows (PowerShell en admin) :"
        echo "    wsl --update"
        echo "    wsl --shutdown"
        echo "  et vérifiez que vos pilotes NVIDIA GeForce / Studio sont installés sous Windows."
    else
        echo "  Ollama utilisera le CPU sauf si le support CUDA WSL2 est activé."
    fi
fi

# 2. Vérification des prérequis système
echo ""
echo "[2/5] Vérification des outils système (curl, zstd, tar, python3, venv)..."
MISSING_PKGS=()
for pkg in curl zstd tar python3; do
    if ! command -v "$pkg" &> /dev/null; then
        MISSING_PKGS+=("$pkg")
    fi
done

if ! python3 -c "import venv" &> /dev/null; then
    MISSING_PKGS+=("python3-venv")
fi

if [ ${#MISSING_PKGS[@]} -gt 0 ]; then
    echo "Installation des dépendances manquantes : ${MISSING_PKGS[*]}"
    sudo apt-get update && sudo apt-get install -y "${MISSING_PKGS[@]}"
else
    echo "✔ Outils système requis présents."
fi

# 3. Vérification / Installation de Ollama
echo ""
echo "[3/5] Vérification d'Ollama..."
if ! command -v ollama &> /dev/null; then
    echo "Installation d'Ollama via le script officiel..."
    curl -fsSL https://ollama.com/install.sh | sh
else
    OLLAMA_PATH="$(command -v ollama)"
    # Timeout de 1s pour éviter tout blocage si le client tente de contacter le serveur hors-ligne
    OLLAMA_VER="$(timeout 1 ollama --version 2>/dev/null || true)"
    if [ -n "$OLLAMA_VER" ]; then
        echo "✔ Ollama est déjà installé : $OLLAMA_VER"
    else
        echo "✔ Ollama est déjà installé ($OLLAMA_PATH)"
    fi
fi

# 4. Préparation de l'environnement virtuel Python
echo ""
echo "[4/5] Mise en place de l'environnement virtuel Python (.venv)..."
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

if [ ! -d ".venv" ]; then
    python3 -m venv .venv
    echo "✔ Environnement virtuel .venv créé."
fi

source .venv/bin/activate
if ! python3 -c "import strands" &> /dev/null; then
    pip install --upgrade pip --quiet
    echo "Installation de strands-agents[ollama]..."
    pip install 'strands-agents[ollama]' --quiet
    echo "✔ Dépendances Python installées avec succès."
else
    echo "✔ Dépendances Python (strands-agents) déjà présentes."
fi

# 5. Démarrage du serveur Ollama et attente
echo ""
echo "[5/5] Vérification et démarrage du service Ollama..."
export OLLAMA_HOST="127.0.0.1:11434"

is_ollama_running() {
    curl -s -f --connect-timeout 1 --max-time 2 "http://127.0.0.1:11434/api/version" &> /dev/null || \
    curl -s -f --connect-timeout 1 --max-time 2 "http://127.0.0.1:11434" &> /dev/null
}

if is_ollama_running; then
    echo "✔ Le serveur Ollama est déjà actif sur http://127.0.0.1:11434"
else
    echo "Démarrage du serveur Ollama..."
    # Tentative systemd non-bloquante sans demander de mot de passe interactif
    if command -v systemctl &> /dev/null && systemctl is-system-running &> /dev/null; then
        sudo -n systemctl start --no-block ollama 2>/dev/null || true
    fi

    if ! is_ollama_running; then
        nohup ollama serve > ollama.log 2>&1 &
        OLLAMA_PID=$!
        echo "Serveur Ollama lancé en tâche de fond (PID: $OLLAMA_PID, logs: ollama.log)"
    fi

    # Attente de disponibilité (jusqu'à 25 secondes)
    WAIT_COUNT=0
    until is_ollama_running || [ $WAIT_COUNT -ge 25 ]; do
        sleep 1
        WAIT_COUNT=$((WAIT_COUNT + 1))
        echo -n "."
    done
    echo ""

    if is_ollama_running; then
        echo "✔ Serveur Ollama prêt !"
    else
        echo "❌ Impossible de contacter le serveur Ollama après 25s. Consultez ollama.log."
        exit 1
    fi
fi

# Lecture du modèle depuis config.properties s'il existe
TARGET_MODEL="llama3.1"
if [ -f "config.properties" ]; then
    CONF_MODEL=$(grep -E '^[[:space:]]*model_id[[:space:]]*=' config.properties | cut -d'=' -f2 | xargs || true)
    if [ -n "$CONF_MODEL" ]; then
        TARGET_MODEL="$CONF_MODEL"
    fi
fi

# Vérification du modèle sélectionné avant de le télécharger s'il est absent.
echo "Vérification du modèle '$TARGET_MODEL' dans Ollama..."
if ! OLLAMA_MODELS="$(ollama list)"; then
    echo "❌ Impossible de récupérer la liste des modèles Ollama." >&2
    exit 1
fi

if awk -v model="$TARGET_MODEL" 'NR > 1 && ($1 == model || $1 == model ":latest") { found = 1 } END { exit !found }' <<< "$OLLAMA_MODELS"; then
    echo "✔ Modèle '$TARGET_MODEL' disponible localement."
else
    MODELFILE="$SCRIPT_DIR/$TARGET_MODEL/Modelfile"
    if [ -f "$MODELFILE" ]; then
        echo "Modèle '$TARGET_MODEL' absent; création à partir de $MODELFILE..."
        if ! ollama create "$TARGET_MODEL" -f "$MODELFILE"; then
            echo "❌ Échec de la création du modèle '$TARGET_MODEL'." >&2
            exit 1
        fi
    else
        echo "Modèle '$TARGET_MODEL' absent; téléchargement avec ollama pull..."
        if ! ollama pull "$TARGET_MODEL"; then
            echo "❌ Échec du téléchargement du modèle '$TARGET_MODEL'." >&2
            exit 1
        fi
    fi
fi

echo ""
echo "=========================================="
echo "✔ Configuration terminée avec succès !"
echo "=========================================="
echo "Commandes disponibles :"
echo "  - Anonymiser les examens : ./run_anonymizer.sh"
echo "  - Dé-anonymiser un fichier : ./deanonymize.sh <fichier>"
echo "  - Gérer les modèles      : ./manage_models.sh"
echo "  - Arrêter Ollama         : ./stop_ollama.sh"
echo ""
