using System.Buffers.Binary;
using System.IO.Compression;

namespace AIROOMCore;

public static class ObsBackdrop
{
    internal const double StageLeft = .031;
    internal const double StageRight = .691;
    internal const double ChatLeft = .716;
    internal const double ChatRight = .969;
    internal const double HeaderTop = .045;
    internal const double HeaderBottom = .173;
    internal const double StageTop = .193;
    internal const double LowerThirdTop = .832;
    internal const double ContentBottom = .952;

    internal static double SeatWidth(int count) => (StageRight - StageLeft) / count;
    internal static double SeatCenter(int index, int count) => StageLeft + SeatWidth(count) * (index + .5);
    internal static double NameplateWidth(int count) => Math.Min(.17, SeatWidth(count) * .8);

    public static string Create(string directory, int width, int height, int hostCount = 0)
    {
        if (width is < 320 or > 7680 || height is < 180 or > 4320)
            throw new IOException("OBS 畫布尺寸超出支援範圍。");
        Directory.CreateDirectory(directory);
        var path = Path.GetFullPath(Path.Combine(directory, $"airoom-studio-v2-{width}x{height}-{hostCount}.png"));
        if (File.Exists(path)) return path;

        using var pixels = new MemoryStream();
        var row = new byte[width * 3 + 1];
        var seatWidth = hostCount > 0 ? SeatWidth(hostCount) : StageRight - StageLeft;
        var nameplateWidth = hostCount > 0 ? NameplateWidth(hostCount) : 0;
        using (var deflate = new ZLibStream(pixels, CompressionLevel.Fastest, leaveOpen: true))
        {
            for (var y = 0; y < height; y++)
            {
                var vertical = (double)y / height;
                for (var x = 0; x < width; x++)
                {
                    var horizontal = (double)x / width;
                    var (red, green, blue) = Pixel(horizontal, vertical, seatWidth, nameplateWidth);
                    var i = x * 3 + 1;
                    row[i] = red;
                    row[i + 1] = green;
                    row[i + 2] = blue;
                }
                deflate.Write(row);
            }
        }

        var temporary = path + "." + Guid.NewGuid().ToString("N") + ".tmp";
        try
        {
            using (var image = File.Create(temporary))
            {
                image.Write(new byte[] { 137, 80, 78, 71, 13, 10, 26, 10 });
                Span<byte> header = stackalloc byte[13];
                header.Clear();
                BinaryPrimitives.WriteInt32BigEndian(header, width);
                BinaryPrimitives.WriteInt32BigEndian(header[4..], height);
                header[8] = 8;
                header[9] = 2;
                WriteChunk(image, "IHDR"u8, header);
                WriteChunk(image, "IDAT"u8, pixels.GetBuffer().AsSpan(0, (int)pixels.Length));
                WriteChunk(image, "IEND"u8, []);
            }
            File.Move(temporary, path, overwrite: true);
        }
        finally { File.Delete(temporary); }
        return path;
    }

    static (byte Red, byte Green, byte Blue) Pixel(double x, double y, double seatWidth, double nameplateWidth)
    {
        const double border = .0018;
        if (x is >= ChatLeft and <= ChatRight && y is >= HeaderTop and <= ContentBottom)
        {
            if (x - ChatLeft < border || ChatRight - x < border || y - HeaderTop < border || ContentBottom - y < border)
                return (51, 63, 76);
            if (y is >= .144 and < .147) return (54, 92, 101);
            return y < .144 ? ((byte)24, (byte)40, (byte)52) : ((byte)17, (byte)25, (byte)35);
        }

        if (x is >= StageLeft and <= StageRight)
        {
            if (y is >= HeaderTop and <= HeaderBottom)
            {
                if (x - StageLeft < .004) return (235, 153, 103);
                if (HeaderBottom - y < border) return (69, 59, 75);
                return (31, 32, 47);
            }

            if (y is >= LowerThirdTop and <= ContentBottom)
            {
                if (y - LowerThirdTop < border) return (125, 90, 88);
                return x < .107 ? ((byte)53, (byte)39, (byte)51) : ((byte)25, (byte)27, (byte)40);
            }

            if (y is >= StageTop and < .812)
            {
                var seat = (x - StageLeft) / seatWidth;
                var offset = seat - Math.Floor(seat) - .5;
                var light = Math.Max(0, 1 - Math.Abs(offset) * 2 - Math.Abs(y - .46));
                var teal = (int)seat % 2 != 0;
                if (nameplateWidth > 0 && Math.Abs(offset) * seatWidth < nameplateWidth / 2 && y is >= .746 and <= .803)
                {
                    if (y <= .749) return teal ? ((byte)115, (byte)207, (byte)202) : ((byte)235, (byte)153, (byte)103);
                    return teal ? ((byte)29, (byte)50, (byte)60) : ((byte)50, (byte)38, (byte)54);
                }
                if (Math.Abs(offset) >= .484) return (48, 49, 65);
                if (y >= .69)
                {
                    var line = y % .033 < .0018 || Math.Abs(offset * (.79 / y) * 9 % 1) < .045;
                    return line ? ((byte)47, (byte)47, (byte)65) : ((byte)29, (byte)29, (byte)43);
                }
                var seam = x % .047 < .0011 ? 4 : 0;
                return ((byte)(21 + light * (teal ? 19 : 48) + seam),
                    (byte)(23 + light * (teal ? 55 : 25) + seam),
                    (byte)(36 + light * (teal ? 50 : 39) + seam));
            }
        }

        return (12, 16, 26);
    }

    static void WriteChunk(Stream stream, ReadOnlySpan<byte> kind, ReadOnlySpan<byte> data)
    {
        Span<byte> number = stackalloc byte[4];
        BinaryPrimitives.WriteInt32BigEndian(number, data.Length);
        stream.Write(number);
        stream.Write(kind);
        stream.Write(data);

        uint checksum = uint.MaxValue;
        foreach (var value in kind) checksum = UpdateChecksum(checksum, value);
        foreach (var value in data) checksum = UpdateChecksum(checksum, value);
        BinaryPrimitives.WriteUInt32BigEndian(number, ~checksum);
        stream.Write(number);
    }

    static uint UpdateChecksum(uint checksum, byte value)
    {
        checksum ^= value;
        for (var bit = 0; bit < 8; bit++)
            checksum = (checksum >> 1) ^ ((checksum & 1) == 0 ? 0 : 0xedb88320u);
        return checksum;
    }
}
