# Share a model with another device

Use **Chat** to ask questions here. Use **Server** when another app needs to ask its own questions. Use **Cluster** when several Macs need to help run the model. A phone or laptop can use the server without joining the cluster.

## On the Mac that runs the server

1. Open **Server**. Pick a text model and click **Start Server**. If Chat or Cluster has already started the server, skip this step.
2. Choose **Add Network User**. Name the person or app. Leave tools off unless the user needs them. Choose **Create Key**. Copy the key now and send it privately. For a key you already have, go to **API Access → Manage** and turn on **Allow network access**.
3. Choose a home or work network you trust. Click **Start Sharing**. Review who can use the model and confirm. If macOS asks, allow local network access for this app.
4. Copy the **Network URL** and **Model ID**. Choose **Save Certificate**. Give the user both values and the public file named **MLX Pro.crt**. Keep the owner key and the server’s private key on this Mac.

## On the other device

1. Join the same private network. Use an app that supports OpenAI chat completions and lets you choose a certificate for the server.
2. Check the certificate with the server owner. In the client app, select the certificate for this connection. Keep certificate checks on. You do not need to trust it for the whole system.
3. Enter the network URL, model ID and your own key. Send a short message. Use text only. If the app asks for a temperature, use zero.

You can also test with curl. Save the certificate in your current folder. Set `MLX_PRO_URL` to the network URL shown in Server and `MLX_PRO_KEY` to your user key. Keep the key out of shell history.

```sh
curl --cacert "MLX Pro.crt" "$MLX_PRO_URL/models" \
  -H "Authorization: Bearer $MLX_PRO_KEY"
```

## Stop sharing

Click **Stop Sharing** to keep using Chat on this Mac. To block one person, turn off their key in **API Access**. Changes apply to the next request or tool call. A call already sent may finish. Turning off the last network key stops sharing. The app also stops sharing when the server stops, the selected address goes away, the Mac sleeps or the app quits.

## If it does not work

- **No network shows up.** Connect to a private Wi-Fi or Ethernet network and click **Refresh**. Guest Wi-Fi may keep devices apart.
- **The app cannot connect.** Use the Network URL, including HTTPS, the port and the final `/v1`. The local address `127.0.0.1` only works on the Mac itself. Check the firewall and Local Network settings on both devices.
- **The key fails.** Check that the user is on and has network access. Old keys start with network access off. If you lose a key, replace it in **API Access**.
- **The certificate fails.** Check the address and date. Get the current certificate from the server owner. The owner can compare its SHA-256 fingerprint in Server. If the app cannot check this certificate, use a client that can.

## Details for administrators

The model runs on the first Mac. Its HTTP listener stays on loopback. Sharing starts a separate HTTPS listener on one private IPv4 address and the same port. It accepts peers from that subnet only, using 10/8, 172.16/12 or 192.168/16. No public addresses, router setup, IPv6, browser requests with Origin, or automatic sharing at login. Keep the service on a trusted network. Do not forward the port to the internet.

The TLS listener accepts a maximum of eight active clients after the handshake and sends one request at a time to the model. Each request must target an allowed [model or tool route](Tools.md) or a [Knowledge route](Knowledge.md#api). Both listeners check the network grant on relayed requests. The coordinator checks access again before a tool runs. Network users never receive the owner key or access to saved chat history. A tool or a cluster can still send data to another service or Mac.

TLS 1.2 or newer is required. The Mac creates a self-signed certificate for the selected IP. Certificates last one year. The server reuses the certificate for that IP and renews an expired one the next time sharing starts. Client apps need the matching public certificate after a change. Private keys stay in the user’s Application Support folder under Network.

These choices follow [Apple’s writing guidance](https://developer.apple.com/design/human-interface-guidelines/writing), [Apple’s local network privacy guide](https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy), [OWASP’s HTTPS guidance](https://cheatsheetseries.owasp.org/cheatsheets/REST_Security_Cheat_Sheet.html#https) and the [Python TLS documentation](https://docs.python.org/3/library/ssl.html).
