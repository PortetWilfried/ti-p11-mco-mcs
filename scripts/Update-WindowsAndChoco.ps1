<#
Auteur      : Wilfried Portet (Technicien IT Open Soleil)
Date        : 03/03/2026
Version     : 1.0
Description : Gestion automatique des mises à jour Windows (PSWindowsUpdate)
              et des applications Chocolatey sur les postes clients.
              Planifié via GPO, exécuté par NT AUTHORITY\SYSTEM,
              du lundi au vendredi à midi.
Revisions   :
- 1.0 : Création du script
#>

# ==============================================================================
# VARIABLES
# ==============================================================================
$computerName    = $env:COMPUTERNAME
$logPath         = "C:\ProgramData\Logs-Scripts"
$logFile         = "$logPath\$computerName-updates.log"
$remoteLogPath   = "\\SRV-MAIN-01\logs\clients_updates"
$dateStamp       = Get-Date -Format "dd-MM-yy_HH-mm-ss"

# ==============================================================================
# INITIALISATION DU LOG
# ==============================================================================

# Créer le dossier local si absent
if (!(Test-Path $logPath)) {
    New-Item -Path $logPath -ItemType Directory -Force | Out-Null
}

# Nettoyage : garder les 60 dernières lignes
if (Test-Path $logFile) {
    $lastLines = Get-Content $logFile | Select-Object -Last 60
    Set-Content -Path $logFile -Value $lastLines
}

Add-Content -Path $logFile -Value ""
Add-Content -Path $logFile -Value "******** Nouvelle execution le $dateStamp sur $computerName ********"

# Fonction d'écriture dans le log
function Write-Log {
    param ([string]$message)
    $timestamp = Get-Date -Format "dd-MM-yy HH:mm:ss"
    Add-Content -Path $logFile -Value "$timestamp - $message"
}

Write-Log "=== Demarrage du script de gestion des mises a jour ==="

# ==============================================================================
# 1. MODULE PSWINDOWSUPDATE
# ==============================================================================
try {
    if (!(Get-Module -ListAvailable -Name PSWindowsUpdate)) {
        Write-Log "Module PSWindowsUpdate absent. Installation en cours..."

        # Installer NuGet silencieusement (requis pour Install-Module)
        Install-PackageProvider -Name NuGet -MinimumVersion 2.8.5.201 -Force -ForceBootstrap | Out-Null

        # Marquer PSGallery comme source de confiance (évite toute confirmation)
        Set-PSRepository -Name "PSGallery" -InstallationPolicy Trusted

        Install-Module -Name PSWindowsUpdate -Force -SkipPublisherCheck -Scope AllUsers -AllowClobber
        Write-Log "Module PSWindowsUpdate installe avec succes."
    } else {
        Write-Log "Module PSWindowsUpdate deja present."
    }
    Import-Module PSWindowsUpdate -Force -ErrorAction Stop
    Write-Log "Module PSWindowsUpdate charge."
}
catch {
    Write-Log "[ERREUR] Impossible de charger PSWindowsUpdate : $_"
}

# ==============================================================================
# 2. MISES A JOUR WINDOWS
# ==============================================================================
try {
    Write-Log "--- Verification des mises a jour Windows ---"
    $updates = Get-WindowsUpdate -MicrosoftUpdate -ErrorAction Stop

    if ($updates.Count -eq 0) {
        Write-Log "Systeme Windows a jour. Aucune mise a jour disponible."
    } else {
        Write-Log "$($updates.Count) mise(s) a jour Windows disponible(s). Installation..."
        Install-WindowsUpdate -MicrosoftUpdate -AcceptAll -IgnoreReboot -ErrorAction Stop
        Write-Log "Mises a jour Windows appliquees avec succes."
    }
}
catch {
    Write-Log "[ERREUR] Probleme lors des mises a jour Windows : $_"
}

# ==============================================================================
# 3. MISES A JOUR CHOCOLATEY
# ==============================================================================
try {
    Write-Log "--- Verification des mises a jour Chocolatey ---"

    if (!(Get-Command choco.exe -ErrorAction SilentlyContinue)) {
        Write-Log "[AVERTISSEMENT] Chocolatey non detecte. Etape ignoree."
    } else {
        $outdated = choco outdated --limit-output 2>$null

        if ($outdated) {
            Write-Log "Applications obsoletes detectees. Mise a jour en cours..."
            choco upgrade all -y --no-progress 2>&1 | ForEach-Object { Write-Log $_ }
            Write-Log "Applications Chocolatey mises a jour avec succes."
        } else {
            Write-Log "Applications Chocolatey a jour. Aucune mise a jour necessaire."
        }
    }
}
catch {
    Write-Log "[ERREUR] Probleme lors des mises a jour Chocolatey : $_"
}

Write-Log "=== Fin du script de gestion des mises a jour ==="

# ==============================================================================
# 4. COPIE DU LOG VERS LE PARTAGE RESEAU
# ==============================================================================
try {
    Copy-Item -Path $logFile -Destination $remoteLogPath -Force
    Write-Log "Log copie vers $remoteLogPath"
}
catch {
    Add-Content -Path $logFile -Value "$(Get-Date -Format 'dd-MM-yy HH:mm:ss') - [ERREUR] Copie log reseau impossible : $_"
}