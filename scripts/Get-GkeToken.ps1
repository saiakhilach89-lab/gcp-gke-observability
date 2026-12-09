#Requires -Version 7.4
# kubectl exec-credential helper used only when gke-gcloud-auth-plugin is unavailable.
$token = (& gcloud auth print-access-token --quiet).Trim()
@{
    apiVersion = 'client.authentication.k8s.io/v1beta1'
    kind       = 'ExecCredential'
    status     = @{
        token               = $token
        expirationTimestamp = (Get-Date).ToUniversalTime().AddMinutes(50).ToString('yyyy-MM-ddTHH:mm:ssZ')
    }
} | ConvertTo-Json -Compress
