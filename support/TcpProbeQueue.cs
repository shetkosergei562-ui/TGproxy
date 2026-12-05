using System;
using System.Collections.Concurrent;
using System.Net.Sockets;
using System.Threading;
using System.Threading.Tasks;

public sealed class TcpProbeQueue
{
    private readonly ConcurrentQueue<int> ready = new ConcurrentQueue<int>();
    private readonly CancellationTokenSource cancellation = new CancellationTokenSource();
    private readonly string[] hosts;
    private readonly int[] ports;
    private readonly int timeoutMs;
    private int nextIndex = -1;
    private int completed;

    public TcpProbeQueue(string[] hosts, int[] ports, int parallel, int timeoutMs)
    {
        this.hosts = hosts;
        this.ports = ports;
        this.timeoutMs = timeoutMs;
        for (int i = 0; i < Math.Min(parallel, hosts.Length); i++)
            Task.Run((Func<Task>)RunAsync);
    }

    public int Completed { get { return Volatile.Read(ref completed); } }

    public int TakeReady()
    {
        int index;
        return ready.TryDequeue(out index) ? index : -1;
    }

    public void Stop()
    {
        cancellation.Cancel();
    }

    private async Task RunAsync()
    {
        while (!cancellation.IsCancellationRequested)
        {
            int index = Interlocked.Increment(ref nextIndex);
            if (index >= hosts.Length)
                return;

            try
            {
                using (var client = new TcpClient())
                using (var timeout = CancellationTokenSource.CreateLinkedTokenSource(cancellation.Token))
                {
                    Task connection = client.ConnectAsync(hosts[index], ports[index]);
                    Task delay = Task.Delay(timeoutMs, timeout.Token);
                    if (await Task.WhenAny(connection, delay).ConfigureAwait(false) == connection)
                    {
                        timeout.Cancel();
                        await connection.ConfigureAwait(false);
                        ready.Enqueue(index);
                    }
                    else
                    {
                        // Disposing the socket can fault a pending connection; observe that result.
                        ObserveFault(connection);
                    }
                }
            }
            catch (SocketException) { }
            catch (ArgumentException) { }
            finally
            {
                Interlocked.Increment(ref completed);
            }
        }
    }

    private static void ObserveFault(Task connection)
    {
        connection.ContinueWith(fault => fault.Exception.Handle(error => true), CancellationToken.None,
            TaskContinuationOptions.OnlyOnFaulted | TaskContinuationOptions.ExecuteSynchronously,
            TaskScheduler.Default);
    }
}
