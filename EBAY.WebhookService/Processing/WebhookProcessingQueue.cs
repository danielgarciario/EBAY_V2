using System.Threading.Channels;

namespace EBAY.WebhookService.Processing;

public sealed class WebhookProcessingQueue
{
    private readonly Channel<long> channel = Channel.CreateUnbounded<long>(new UnboundedChannelOptions { SingleReader = true, SingleWriter = false });
    public bool TryEnqueue(long receptionId) => channel.Writer.TryWrite(receptionId);
    public ChannelReader<long> Reader => channel.Reader;
}
